# frozen_string_literal: true

require 'rails_helper'

# Which settings an administrator is offered depends on how the installation is run:
# SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS (the operator manages the infrastructure for every
# account) and HIDE_SETTINGS (sections the operator hides). Every "hidden" case has a
# default-configuration control showing the same link IS rendered without the switch.
describe 'Settings visibility' do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:, role: 'admin') }

  before { sign_in(admin) }

  def links_on_profile_page(path)
    get settings_profile_index_path
    expect(response).to have_http_status(:ok)

    response.body.scan(%(href="#{path}")).size
  end

  def test_mode_forms
    response.body.scan('action="/testing_account"').size
  end

  describe 'by default' do
    it 'offers Account, E-Signature, SSO, Plans and Test mode, and no separate Console link' do
      expect(links_on_profile_page('/settings/account')).to be >= 1
      expect(links_on_profile_page('/settings/esign')).to be >= 1
      expect(links_on_profile_page('/settings/sso')).to be >= 1
      expect(links_on_profile_page('/settings/subscriptions')).to be >= 1
      expect(test_mode_forms).to be >= 1
      expect(response.body).not_to include('>Console<')
      expect(Rails.application.routes.named_routes.key?(:settings_sso_index)).to be(true)
    end

    it 'lets an administrator change the application URL on the Account page' do
      allow(Docuseal).to receive(:refresh_default_url_options!) # keep the process-wide URL untouched
      get settings_account_path
      expect(response.body).to include('encrypted_config[value]')

      patch settings_account_path, params: { account: { name: account.name },
                                             encrypted_config: { value: 'https://sign.example.test' } }

      saved = EncryptedConfig.find_by(account:, key: EncryptedConfig::APP_URL_KEY)
      expect(saved&.value).to eq('https://sign.example.test')
    end

    it 'lets an administrator enter test mode' do
      expect { post testing_account_path }.to change(Account, :count).by(1)
      expect(response).to have_http_status(:redirect)
    end
  end

  describe 'with SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS=true' do
    around do |example|
      with_routes_for('SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS' => 'true') { example.run }
    end

    it 'hides E-Signature and SSO and does not route SSO' do
      expect(links_on_profile_page('/settings/esign')).to eq(0)
      expect(links_on_profile_page('/settings/sso')).to eq(0)
      expect(links_on_profile_page('/settings/account')).to be >= 1 # unchanged by this switch

      expect { get '/settings/sso' }.to raise_error(ActionController::RoutingError)
    end

    it 'neither shows nor saves the application URL' do
      allow(Docuseal).to receive(:refresh_default_url_options!)
      get settings_account_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('encrypted_config[value]')

      patch settings_account_path, params: { account: { name: 'Renamed' },
                                             encrypted_config: { value: 'https://attacker.example.test' } }

      expect(account.reload.name).to eq('Renamed')
      expect(EncryptedConfig.find_by(account:, key: EncryptedConfig::APP_URL_KEY)).to be_nil
    end
  end

  describe 'with AUTH_MODE=external' do
    it 'does not route SSO' do
      with_routes_for('AUTH_MODE' => 'external') do
        expect(Rails.application.routes.named_routes.key?(:settings_sso_index)).to be(false)
      end
    end
  end

  describe 'with HIDE_SETTINGS' do
    around do |example|
      with_env('HIDE_SETTINGS' => ' Account, plans ,test_mode') { example.run }
    end

    it 'hides the Account and Plans links and every Test mode toggle' do
      expect(links_on_profile_page('/settings/account')).to eq(0)
      expect(links_on_profile_page('/settings/subscriptions')).to eq(0)
      expect(test_mode_forms).to eq(0)
    end

    it 'keeps the hidden pages themselves routed' do
      get settings_account_path
      expect(response).to have_http_status(:ok)
    end

    it 'refuses to enter test mode and creates no testing account' do
      expect { post testing_account_path }.not_to change(Account, :count)
      expect(response).to have_http_status(:not_found)
    end
  end
end
