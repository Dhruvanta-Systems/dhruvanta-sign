# frozen_string_literal: true

module Api
  class ApiBaseController < ActionController::API
    include ActiveStorage::SetCurrent
    include Pagy::Method
    include SendRateLimited

    DEFAULT_LIMIT = 10
    MAX_LIMIT = 100

    impersonates :user, with: ->(uuid) { User.find_by(uuid:) }

    wrap_parameters false

    before_action :sync_active_storage_url_options
    before_action :authenticate_service_client!, if: :service_jwt_request?
    before_action :enforce_oidc_session, if: -> { Extensions.external_auth? && !service_jwt_request? }
    before_action :authenticate_user!
    before_action :require_terms_acceptance, if: -> { TermsOfUse.version && !service_jwt_request? }
    check_authorization

    rescue_from Params::BaseValidator::InvalidParameterError do |e|
      render json: { error: e.message }, status: :unprocessable_content
    end

    rescue_from Extensions::GateError do |e|
      status = { Extensions::LimitExceeded => :payment_required,
                 Extensions::AccountSuspended => :forbidden,
                 Extensions::FeatureUnavailable => :unprocessable_content }.fetch(e.class, :service_unavailable)

      render json: { error: e.message }, status:
    end

    rescue_from RateLimit::LimitApproached do |e|
      Rollbar.error(e) if defined?(Rollbar)

      render json: { error: 'Too many requests' }, status: :too_many_requests
    end

    unless Rails.env.development?
      rescue_from CanCan::AccessDenied do |e|
        render json: { error: access_denied_error_message(e) }, status: :forbidden
      end

      rescue_from JSON::ParserError do |e|
        Rollbar.warning(e) if defined?(Rollbar)

        render json: { error: "JSON parse error: #{e.message}" }, status: :unprocessable_content
      end
    end

    def default_url_options
      return {} if Rails.env.test?

      Docuseal.default_url_options
    end

    private

    def sync_active_storage_url_options
      return if Rails.env.test?

      opts = Docuseal.default_url_options
      return if opts[:host].blank? || opts[:host] == 'localhost'

      ActiveStorage::Current.url_options = opts
    end

    def access_denied_error_message(error)
      return 'Not authorized' if request.headers['X-Auth-Token'].blank?
      return 'Not authorized' unless error.subject.is_a?(ActiveRecord::Base)
      return 'Not authorized' unless error.subject.respond_to?(:account_id)

      linked_account_record_exists =
        if current_user.account.testing?
          current_user.account.linked_account_accounts.where(account_type: 'testing')
                      .exists?(account_id: error.subject.account_id)
        else
          current_user.account.testing_accounts.exists?(id: error.subject.account_id)
        end

      return 'Not authorized' unless linked_account_record_exists

      object_name = error.subject.model_name.human
      id = error.subject.id

      if current_user.account.testing?
        "#{object_name} #{id} not found using testing API key; Use production API key to " \
          "access production #{object_name.downcase.pluralize}."
      else
        "#{object_name} #{id} not found using production API key; Use testing API key to " \
          "access testing #{object_name.downcase.pluralize}."
      end
    end

    def paginate(relation, field: :id)
      result = relation.order(field => :desc)
                       .limit([params.fetch(:limit, DEFAULT_LIMIT).to_i, MAX_LIMIT].min)

      if field == :id
        result = result.where(id: ...params[:after].to_i) if params[:after].present?
        result = result.where(id: (params[:before].to_i + 1)...) if params[:before].present?
      else
        result = result.where(field => ...params[:after]) if params[:after].present?
        result = result.where(field => (params[:before] + 1)...) if params[:before].present?
      end

      result
    end

    # With external sign-in the provider's session is the only session: a call that
    # authenticates by the browser cookie needs an active registry row, exactly as a
    # page does (see ApplicationController#enforce_oidc_session). A call that carries an
    # API token is judged by the token alone: the cookie is neither read nor needed.
    def enforce_oidc_session
      return if request.headers['X-Auth-Token'].present?

      user = warden.authenticate(scope: :user)
      return unless user

      registry = OidcSession.for_token(session[:oidc_session])
      return if registry && registry.user_id == user.id

      sign_out(:user)
      render json: { error: 'Not authenticated' }, status: :unauthorized
    end

    # The accept step (see TermsOfUse): reading and deleting stay open. A service identity is
    # not a person and is not asked.
    def require_terms_acceptance
      return if request.get? || request.head? || request.delete?

      # A cookie call is the signed-in person's own, also in test mode.
      person = request.headers['X-Auth-Token'].present? ? current_user : warden.user(:user)
      return unless TermsOfUse.pending?(person)

      render json: { error: 'Accept the terms of use in the web app first.', code: TermsOfUse::ERROR_CODE },
             status: :forbidden
    end

    # Another service calling with a bearer JWT (see ServiceAuth::ApiClients). Only when
    # the feature is configured and no X-Auth-Token is sent; such a request never
    # uses the browser cookie.
    def service_jwt_request?
      request.headers['X-Auth-Token'].blank? && request.headers['Authorization'].to_s.start_with?('Bearer ') &&
        ServiceAuth::ApiClients.enabled?
    end

    # 401: no usable token (bad signature, expired, wrong audience or issuer).
    # 403: a valid token that may not do this (missing scope, unmapped, inactive or admin user).
    def authenticate_service_client!
      scope = service_scope
      return render_service_error(:forbidden) if scope.nil?

      verified = ServiceAuth::ServiceClientJwtVerifier.new(
        required_scope: scope, expected_issuer: ServiceAuth::ApiClients.issuer, require_account: false
      ).verify(request.headers['Authorization'].to_s.sub(/\ABearer\s+/, ''))

      @service_user = ServiceAuth::ApiClients.user_for(verified.subject)
      @service_subject = verified.subject
      @current_user = @service_user

      render_service_error(:forbidden) unless @service_user
    rescue ServiceAuth::ServiceClientJwtVerifier::VerificationError => e
      status = e.code == 'service-token-wrong-aud' ? :unauthorized : e.http_status

      render_service_error(status)
    end

    # Deleting or archiving a submission needs its own scope, never implied by the others.
    def service_scope
      if request.delete? && controller_path == 'api/submissions' && action_name == 'destroy'
        ServiceAuth::ApiClients.delete_scope
      else
        ServiceAuth::ApiClients.scope_for(request.request_method)
      end
    end

    # One structured line, written after the action succeeded, for an action taken by a
    # service identity. It names the identity and the acting user and holds no personal data.
    def audit_service_action(event, **data)
      Rails.logger.info(
        ServiceAuth::LogSafe.line(event:, at: Time.current.utc.iso8601, service_subject: @service_subject,
                                  user_id: current_user.id, account_id: current_user.account_id, **data)
      )
    end

    def render_service_error(status)
      message = { unauthorized: 'Not authenticated', forbidden: 'Forbidden' }.fetch(status, 'Service unavailable')

      render json: { error: message }, status:
    end

    def authenticate_user!
      render json: { error: 'Not authenticated' }, status: :unauthorized unless current_user
    end

    def current_user
      return @service_user if service_jwt_request?
      return super if request.headers['X-Auth-Token'].blank?

      @current_user ||= begin
        sha256 = Digest::SHA256.hexdigest(request.headers['X-Auth-Token'])

        User.joins(:access_token).active.find_by(access_token: { sha256: })
      end
    end

    def current_account
      current_user&.account
    end

    def set_noindex_headers
      headers['X-Robots-Tag'] = 'noindex'
    end

    def set_security_headers
      response.headers['X-Content-Type-Options'] = 'nosniff'
    end

    def set_cors_headers
      headers['Access-Control-Allow-Origin'] = '*'
      headers['Access-Control-Allow-Methods'] = 'POST, GET, PUT, PATCH, DELETE, OPTIONS'
      headers['Access-Control-Allow-Headers'] = '*'
      headers['Access-Control-Max-Age'] = '1728000'
      headers['Access-Control-Allow-Credentials'] = true
    end
  end
end
