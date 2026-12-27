# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Add recipients window' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }

  shared_examples 'a window that sends only where it can' do
    before do
      allow(Accounts).to receive(:can_send_emails?).and_return(true)
      sign_in(user)
      visit template_path(template)
      click_link 'send_to_recipients_button'
      find('label[for="option_detailed"]').click
    end

    it 'does not offer to send to a person known only by phone number' do
      within '#detailed' do
        fill_in "detailed_phone_#{template.submitters.first['uuid']}", with: '+15555550123'

        expect(find('toggle-send-title')).to have_text(/#{I18n.t('add_recipients')}/i)

        fill_in "detailed_email_#{template.submitters.first['uuid']}", with: 'signer@example.test'

        expect(find('toggle-send-title')).to have_text(/\A\s*#{I18n.t('send')}\s*\z/i)
      end
    end
  end

  context 'with the default settings' do
    it_behaves_like 'a window that sends only where it can'
  end

  # The settings of an installation whose operator manages the infrastructure. Sign-in stays
  # local here: the browser has no sign-in provider to go to.
  context 'with operator managed infrastructure' do
    around do |example|
      env = { 'HOSTED_MODE' => 'false', 'SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS' => 'true',
              'HIDE_SETTINGS' => 'account,plans,test_mode' }

      with_routes_for(env) { example.run }
    end

    it_behaves_like 'a window that sends only where it can'
  end
end
