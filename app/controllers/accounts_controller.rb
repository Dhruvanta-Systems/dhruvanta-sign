# frozen_string_literal: true

class AccountsController < ApplicationController
  LOCALE_OPTIONS = {
    'en-US' => 'English (United States)',
    'en-GB' => 'English (United Kingdom)',
    'fr-FR' => 'Français',
    'es-ES' => 'Español',
    'pt-PT' => 'Português',
    'de-DE' => 'Deutsch',
    'it-IT' => 'Italiano',
    'nl-NL' => 'Nederlands'
  }.freeze

  NAME_MAX_LENGTH = 100

  # The deletion is offered only in multitenant mode, so it is answered only there.
  before_action -> { head :not_found unless Docuseal.multitenant? }, only: :destroy
  before_action :load_account
  require_step_up :account_deletion, only: :destroy
  authorize_resource :account

  def show; end

  def update
    add_account_errors(account_params)

    # Nothing is assigned: the page itself needs a language and a time zone that work.
    return render :show, status: :unprocessable_content if current_account.errors.any?

    current_account.update!(account_params)

    # The application URL serves every account: with operator-managed infrastructure it is
    # the operator's, and an account admin cannot change it here.
    unless Docuseal.multitenant? || Extensions.operator_managed_infra?
      @encrypted_config = EncryptedConfig.find_or_initialize_by(account: current_account,
                                                                key: EncryptedConfig::APP_URL_KEY)

      if can?(:manage, @encrypted_config)
        @encrypted_config.assign_attributes(app_url_params)

        unless URI.parse(@encrypted_config.value.to_s).class.in?([URI::HTTP, URI::HTTPS])
          @encrypted_config.errors.add(:value, I18n.t('should_be_a_valid_url'))

          return render :show, status: :unprocessable_content
        end

        @encrypted_config.save!

        Docuseal.refresh_default_url_options!
      end
    end

    with_locale do
      redirect_to settings_account_path, notice: I18n.t('account_information_has_been_updated')
    end
  rescue ActiveRecord::RecordInvalid
    render :show, status: :unprocessable_content
  end

  def destroy
    authorize!(:manage, current_account)

    removed_email = true_user.email.sub('@', '+removed@')
    removed_email = true_user.email.sub('@', "+removed#{Time.current.to_i}@") if User.exists?(email: removed_email)

    true_user.skip_reconfirmation!
    true_user.update!(locked_at: Time.current, archived_at: Time.current, email: removed_email)
    true_user.account.update!(archived_at: Time.current)

    # rubocop:disable-next Layout/LineLength
    render turbo_stream: turbo_stream.replace(
      :account_delete_button,
      html: helpers.tag.p(I18n.t('your_account_will_be_permanently_deleted_within_2_months_please_contact_us_if_you_want_to_keep_your_account')) +
            helpers.tag.br +
            helpers.tag.p(I18n.t('your_email_address_has_been_released_immediately_you_can_now_be_added_to_your_company_team_without_waiting_for_the_deletion_period_to_end'))
    )
  end

  private

  def load_account
    @account = current_account
  end

  def account_params
    params.require(:account).permit(:name, :timezone, :locale)
  end

  # These checks are for this form only. A model validation would also stop every other save
  # of an older account whose values do not pass.
  def add_account_errors(attrs)
    errors = current_account.errors

    if attrs.key?(:name) && attrs[:name] != current_account.name
      name = attrs[:name].to_s.strip

      errors.add(:name, :blank) if name.blank?
      errors.add(:name, :too_long, count: NAME_MAX_LENGTH) if name.length > NAME_MAX_LENGTH
    end

    errors.add(:locale, :inclusion) if attrs.key?(:locale) && !LOCALE_OPTIONS.key?(attrs[:locale])
    errors.add(:timezone, :inclusion) if attrs.key?(:timezone) && !offered_timezone?(attrs[:timezone])
  end

  # The form lists the known zones and, when it is another one, the account's own.
  def offered_timezone?(timezone)
    timezone == current_account.timezone || ActiveSupport::TimeZone.all.any? { |zone| zone.name == timezone }
  end

  def app_url_params
    return {} if params[:encrypted_config].blank?

    params.require(:encrypted_config).permit(:value)
  end
end
