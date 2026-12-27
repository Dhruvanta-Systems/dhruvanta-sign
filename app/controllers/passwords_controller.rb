# frozen_string_literal: true

class PasswordsController < Devise::PasswordsController
  # rubocop:disable-next Rails/LexicallyScopedActionFilter
  skip_before_action :require_no_authentication, only: %i[edit update]

  around_action :with_browser_locale

  class Current < ActiveSupport::CurrentAttributes
    attribute :user
  end

  def create
    # Said before any account is looked up, so it tells nothing about who has one.
    return redirect_to new_session_path(resource_name), alert: I18n.t('this_installation_cannot_send_email') if Accounts.mail_undeliverable?(nil)

    super do |resource|
      resource.errors.clear unless Docuseal.multitenant?
    end
  end

  def update
    super do |resource|
      Current.user = resource
    end
  end

  private

  def after_resetting_password_path_for(_)
    new_session_path(resource_name)
  end
end
