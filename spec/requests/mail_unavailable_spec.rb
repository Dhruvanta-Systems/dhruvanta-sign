# frozen_string_literal: true

require 'rails_helper'

# Where mail cannot be sent, nothing is recorded or shown as sent.
RSpec.describe 'Mail cannot be sent' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: user) }
  let(:submitter) { submission.submitters.first }

  before { allow(Accounts).to receive(:mail_undeliverable?).and_call_original }

  def invite
    post "/templates/#{template.id}/submissions", params: { emails: 'signer@example.test', send_email: '1' }
  end

  it 'adds recipients without marking them as sent and says to copy the link' do
    sign_in(user)

    invite

    expect(flash[:notice]).to include(I18n.t('no_email_was_sent_copy_the_link'))
    expect(Submitter.last.sent_at).to be_nil
  end

  it 'does not claim a send from the send button' do
    sign_in(user)

    post "/submitters/#{submitter.id}/send_email"

    expect(flash[:alert]).to eq(I18n.t('no_email_was_sent_copy_the_link'))
    expect(SendSubmitterInvitationEmailJob.jobs).to be_empty
  end

  it 'records no send event from the invitation job' do
    SendSubmitterInvitationEmailJob.new.perform('submitter_id' => submitter.id)

    expect(submitter.submission_events.where(event_type: 'send_email')).to be_empty
    expect(submitter.reload.sent_at).to be_nil
  end

  it 'counts the HTTP mail API as a way to send' do
    with_env('SMTP_ADDRESS' => nil, 'MAIL_API_ENABLED' => 'true') do
      expect(Accounts.can_send_emails?(account)).to be(true)
    end
  end

  it 'does not count an unsent recipient as sent in analytics' do
    allow(Extensions).to receive(:feature?).and_return(true)
    sign_in(user)
    submitter

    get '/analytics'

    expect(Nokogiri::HTML(response.body).at_css('.stat-value').text).to eq('0')
  end

  describe 'the page after signing' do
    let(:notice) { I18n.t('download_your_copy_now_no_email_is_sent') }

    def completed_page
      get "/s/#{submitter.slug}/completed"

      expect(response).to have_http_status(:ok)

      Nokogiri::HTML(response.body).text
    end

    before { submitter.update!(completed_at: 5.minutes.ago) }

    it 'asks the signer to download the copy now' do
      expect(completed_page).to include(notice)
    end

    it 'does not ask when a copy can be sent' do
      with_env('SMTP_ADDRESS' => 'smtp.example.test') { expect(completed_page).not_to include(notice) }
    end

    it 'asks a signer without an email address even when mail is configured' do
      submitter.update!(email: nil)

      with_env('SMTP_ADDRESS' => 'smtp.example.test') { expect(completed_page).to include(notice) }
    end

    it 'does not ask once the download is no longer offered' do
      submitter.update!(completed_at: 31.minutes.ago)

      expect(completed_page).not_to include(notice)
    end
  end

  it 'marks recipients as sent and says nothing new when mail is configured' do
    sign_in(user)

    with_env('SMTP_ADDRESS' => 'smtp.example.test') { invite }

    expect(flash[:notice]).to eq(I18n.t('new_recipients_have_been_added'))
    expect(Submitter.last.sent_at).to be_present
  end
end
