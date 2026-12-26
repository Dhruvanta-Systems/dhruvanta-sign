# frozen_string_literal: true

class DashboardController < ApplicationController
  skip_before_action :authenticate_user!, only: %i[index]

  before_action :maybe_redirect_product_url
  before_action :maybe_render_landing
  before_action :maybe_redirect_mfa_setup

  skip_authorization_check

  def index
    if cookies.permanent[:dashboard_view] == 'submissions'
      SubmissionsDashboardController.dispatch(:index, request, response)
    else
      TemplatesDashboardController.dispatch(:index, request, response)
    end
  end

  private

  def maybe_redirect_product_url
    return if !Docuseal.multitenant? || signed_in?

    redirect_to Docuseal::PRODUCT_URL, allow_other_host: true, status: :moved_permanently
  end

  def maybe_redirect_mfa_setup
    return unless signed_in?
    return if Extensions.external_auth?
    return if current_user.otp_required_for_login

    return if !current_user.otp_required_for_login && !AccountConfig.exists?(value: true,
                                                                             account_id: current_user.account_id,
                                                                             key: AccountConfig::FORCE_MFA)

    redirect_to mfa_setup_path, notice: I18n.t('setup_2fa_to_continue')
  end

  def maybe_render_landing
    return if signed_in?
    return redirect_to(oidc_start_path(return_to: dashboard_index_path)) if sign_in_first?

    render 'pages/landing'
  end

  # With external sign-in a signed-out person who opens the dashboard wants to sign in. The root path
  # keeps the landing page: people arrive there after signing out.
  def sign_in_first?
    Extensions.external_auth? && request.path == dashboard_index_path
  end
end
