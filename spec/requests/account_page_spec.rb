# frozen_string_literal: true

require 'rails_helper'

# What the Account page accepts, refuses and offers.
RSpec.describe 'Account page' do
  let(:account) { create(:account, name: 'Example', timezone: 'Berlin', locale: 'en-GB') }
  let(:user) { create(:user, account:, role: 'admin') }

  before do
    allow(Docuseal).to receive(:refresh_default_url_options!) # keep the process-wide URL untouched
    sign_in(user)
  end

  def update_account(attrs)
    unchanged = { name: 'Example', timezone: 'Berlin', locale: 'en-GB' }

    # The application URL is part of the form of a plain installation.
    patch settings_account_path, params: { account: unchanged.merge(attrs),
                                           encrypted_config: { value: 'https://sign.example.com' } }
  end

  def shown_errors
    Nokogiri::HTML(response.body).css('form .text-red-400').map { |node| node.text.squish }
  end

  describe 'an update' do
    it 'saves a name, a time zone and a language that the form offers' do
      update_account(name: '  New name ', timezone: 'Tokyo', locale: 'de-DE')

      expect(response).to redirect_to(settings_account_path)
      expect(account.reload).to have_attributes(name: 'New name', timezone: 'Tokyo', locale: 'de-DE')
    end

    it 'refuses a value that would break the pages or the documents, and shows the page with the old ones' do
      { locale: ['xx-XX', '', 'en-US; x'], timezone: ['Mars/Olympus', '', 'Europe/Berlin'],
        name: ['', '   ', 'a' * 101] }.each do |field, values|
        values.each do |value|
          update_account(name: 'Changed', timezone: 'Tokyo', locale: 'de-DE', field => value)

          expect(response).to have_http_status(:unprocessable_content), "#{field}=#{value} got #{response.status}"
          expect(shown_errors.size).to eq(1)
          expect(account.reload).to have_attributes(name: 'Example', timezone: 'Berlin', locale: 'en-GB')
        end
      end

      form = Nokogiri::HTML(response.body)
      expect(form.at_css('[name="account[timezone]"] option[selected]')['value']).to eq('Berlin')
      expect(form.at_css('[name="account[locale]"] option[selected]')['value']).to eq('en-GB')

      get settings_account_path
      expect(response).to have_http_status(:ok)
    end

    it 'accepts a name of 100 characters' do
      update_account(name: 'a' * 100)

      expect(account.reload.name.length).to eq(100)
    end

    it 'keeps an older long name and a zone outside the list when they are sent back unchanged' do
      account.update!(name: 'a' * 150, timezone: 'Europe/Oslo')
      update_account(name: account.name, timezone: 'Europe/Oslo', locale: 'fr-FR')

      expect(response).to redirect_to(settings_account_path)
      expect(account.reload).to have_attributes(name: 'a' * 150, timezone: 'Europe/Oslo', locale: 'fr-FR')
    end

    it 'is refused to an editor and a viewer' do
      %w[editor viewer].each do |role|
        sign_in(create(:user, account:, role:))
        update_account(name: 'Changed')

        expect(response).to redirect_to('/')
        expect(account.reload.name).to eq('Example')
      end
    end
  end

  describe 'the deletion' do
    let!(:email) { user.email }

    def expect_account_to_work
      expect(account.reload.archived_at).to be_nil
      expect(user.reload).to have_attributes(archived_at: nil, locked_at: nil, email:)

      sign_in(user)
      get settings_account_path
      expect(response).to have_http_status(:ok)
    end

    it 'has no route, whichever way DELETE is sent' do
      requests = [-> { delete '/settings/account' },
                  -> { post '/settings/account', params: { _method: 'delete' } },
                  -> { post '/settings/account', headers: { 'X-HTTP-Method-Override' => 'DELETE' } }]

      requests.each do |request|
        sign_in(user)
        expect(&request).to raise_error(ActionController::RoutingError)
      end

      expect_account_to_work
    end

    it 'still takes the update the same way the form sends it' do
      post '/settings/account', params: { _method: 'patch', account: { name: 'New name' } }

      expect(account.reload.name).to eq('New name')
    end

    it 'keeps its route in multitenant mode, and is refused by the controller without it' do
      multitenant = true
      allow(Docuseal).to receive(:multitenant?) { multitenant }
      Rails.application.reload_routes!

      route = Rails.application.routes.recognize_path('/settings/account', method: :delete)
      expect(route).to include(action: 'destroy')

      multitenant = false
      delete '/settings/account'

      expect(response).to have_http_status(:not_found)

      Rails.application.reload_routes!
      expect_account_to_work
    ensure
      multitenant = false
      Rails.application.reload_routes!
    end
  end

  describe 'the instance-wide switches' do
    after { Docuseal.instance_variable_set(:@fulltext_search, nil) }

    it 'are offered by a plain installation' do
      get settings_account_path, params: { reindex: 'true' }

      expect(response.body).to include(%(value="#{AccountConfig::FORCE_MFA}"))
      expect(response.body).to include('/settings/search_entries_reindex')

      expect { post '/settings/search_entries_reindex' }.to change { ReindexAllSearchEntriesJob.jobs.size }.by(1)
    end

    it 'are refused by the controller when the operator manages the infrastructure' do
      with_env('SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS' => 'true') do
        expect { post '/settings/search_entries_reindex' }.not_to(change { ReindexAllSearchEntriesJob.jobs.size })
      end

      expect(response).to have_http_status(:not_found)
      expect(AccountConfig.where(key: :fulltext_search)).to be_empty
    end
  end
end
