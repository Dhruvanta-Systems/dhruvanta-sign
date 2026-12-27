# frozen_string_literal: true

# The accept step on web pages (see TermsOfUse). Every request that is not a read or a delete
# needs it, so a new action is covered without being listed here; EXEMPT names what must keep
# working without it.
module TermsRequired
  extend ActiveSupport::Concern

  EXEMPT = [
    # signing pages, also when the person signing has an account
    'start_form_resubmit', 'send_submission_email',
    'submit_form', 'submit_form_decline', 'submit_form_delegate', 'submit_form_invite',
    'submit_form_email_2fas', 'submit_form_voice_signature', 'submit_form_video_kyc',
    # signing in, joining and first-run setup
    'oidc', 'pending_invitations', 'invitations', 'setup', 'mfa_setup', 'terms_acceptances',
    # a person's own security and display choices
    'profile', 'api_settings', 'reveal_access_token', 'user_configs', 'testing_accounts',
    # account switches and bringing back an archived item
    'accounts', 'account_configs', 'templates_restore', 'submissions_unarchive'
  ].freeze

  # The start pages of a template are signing pages only while its link is shared: otherwise
  # only its account gets through, and that creates a signing request.
  SHARED_LINK_ONLY = %w[start_form start_form_email_2fa_send].freeze

  # Pages that are read with GET but only serve to change a document.
  EDITORS = ['templates#edit'].freeze

  included do
    before_action :require_terms_acceptance, if: -> { TermsOfUse.version && user_signed_in? }, unless: :devise_controller?
    helper_method :terms_pending?
  end

  private

  def terms_pending?
    user_signed_in? && TermsOfUse.pending?(true_user)
  end

  def require_terms_acceptance
    return unless terms_required_here? && terms_pending?

    if request.headers['Accept'].to_s.include?('text/html')
      redirect_to terms_acceptance_path(return_to: terms_return_path), status: :see_other
    else
      render json: { error: I18n.t('accept_the_terms_to_continue'), code: TermsOfUse::ERROR_CODE }, status: :forbidden
    end
  end

  def terms_required_here?
    return true if EDITORS.include?("#{controller_path}##{action_name}")

    return false if request.get? || request.head? || request.delete? || EXEMPT.include?(controller_path)

    SHARED_LINK_ONLY.exclude?(controller_path) || !Template.find_by(slug: params[:slug])&.shared_link?
  end

  def terms_return_path
    return request.fullpath if request.get? || request.head?

    SafeReturnPath.call(URI.parse(request.referer.to_s).request_uri) if request.referer.to_s.start_with?(request.base_url)
  rescue URI::InvalidURIError
    nil
  end
end
