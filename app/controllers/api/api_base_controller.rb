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
    before_action :enforce_oidc_session, if: -> { Extensions.external_auth? }
    before_action :authenticate_user!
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

    def authenticate_user!
      return if current_user

      if token_expired?
        response.headers['WWW-Authenticate'] = 'Bearer error="invalid_token", error_description="The API token expired"'

        return render json: { error: 'API token expired. Generate a new token in the settings.', code: 'token_expired' },
                      status: :unauthorized
      end

      render json: { error: 'Not authenticated' }, status: :unauthorized
    end

    def token_expired?
      header = request.headers['X-Auth-Token']

      header.present? && AccessToken.where(sha256: Digest::SHA256.hexdigest(header), expires_at: ..Time.current).exists?
    end

    def current_user
      return super if request.headers['X-Auth-Token'].blank?

      @current_user ||= begin
        sha256 = Digest::SHA256.hexdigest(request.headers['X-Auth-Token'])

        User.joins(:access_token).merge(AccessToken.unexpired).active.find_by(access_token: { sha256: })&.tap do |user|
          user.access_token.stamp_expiry!
        end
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
