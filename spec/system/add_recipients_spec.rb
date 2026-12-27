# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Add recipients window' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }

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
