# frozen_string_literal: true

require 'rails_helper'

# DEFAULT_TIMEZONE: the time zone of an account made at a first sign-in.
RSpec.describe Oidc::Linker do
  around { |example| with_env('OIDC_ISSUER' => 'https://op.example.com') { example.run } }

  def account_with(timezone, subject: SecureRandom.uuid)
    with_env('DEFAULT_TIMEZONE' => timezone) do
      described_class.call({ 'sub' => subject, 'email' => "#{subject}@example.test", 'email_verified' => true,
                             'name' => 'New Person' }).account
    end
  end

  it 'gives a new account the configured time zone, under a name the settings page offers' do
    expect(account_with('Kolkata').timezone).to eq('Kolkata')

    account = account_with(' Asia/Kolkata ')
    expect(account.tz_info.canonical_identifier).to eq('Asia/Kolkata')
    expect(ActiveSupport::TimeZone.all.map(&:name)).to include(account.timezone)
  end

  it 'uses UTC without a value or with an unknown one' do
    [nil, '', '  ', 'Mars/Olympus', '../../etc/passwd'].each do |value|
      expect(account_with(value).timezone).to eq('UTC')
    end
  end

  it 'does not touch an existing account' do
    subject_id = SecureRandom.uuid
    account_with(nil, subject: subject_id)

    expect(account_with('Tokyo', subject: subject_id).reload.timezone).to eq('UTC')
  end
end
