# frozen_string_literal: true

require 'rails_helper'

# The code e-mail of a shared link is recorded on the template, with the signer's address.
RSpec.describe Template do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:email) { 'signer@example.test' }

  def record_code_email
    EmailEvent.create!(tag: 'otp_verification_email', emailable: template, account:, email:, event_type: :send,
                       message_id: SecureRandom.uuid, data: {}, event_datetime: Time.current)
  end

  def submission_for(address)
    create(:submission, template:, created_by_user: user).tap do |submission|
      create(:submitter, submission:, account:, email: address, uuid: template.submitters.first['uuid'])
    end
  end

  before { record_code_email }

  it 'go with the template' do
    template.destroy!

    expect(EmailEvent.where(email:)).to be_empty
  end

  it "go with the signer's only document, and stay while another one has the same address" do
    first = submission_for(email)
    second = submission_for(email)

    Submission.find(first.id).destroy!
    expect(EmailEvent.where(email:).count).to eq(1)

    Submission.find(second.id).destroy!
    expect(EmailEvent.where(email:)).to be_empty
  end
end
