# frozen_string_literal: true

require 'rails_helper'

# Whether a document is signed after each signer ("multiple") or once at the end is the choice
# of the account that sent it, never of another account.
RSpec.describe Submissions::GenerateResultAttachments, '.fetch_sign_reason' do
  let(:account) { create(:account) }
  let(:template) do
    create(:template, account:, author: create(:user, account:), submitter_count: 2, attachment_count: 0)
  end
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: template.author) }
  let(:other_account) { create(:account) }

  # The first of two signers has finished: only "multiple" signs the file now.
  def signed_now?
    submitter = submission.submitters.first
    submitter.update!(completed_at: Time.current)

    described_class.fetch_sign_reason(submitter).present?
  end

  def prefer(owner, value)
    AccountConfig.create!(account: owner, key: AccountConfig::ESIGNING_PREFERENCE_KEY, value:)
  end

  it 'is not changed by the preference of another account' do
    prefer(other_account, 'multiple')

    expect(signed_now?).to be(false)
  end

  it 'follows the own preference when the other row is older' do
    prefer(other_account, 'single')
    prefer(account, 'multiple')

    expect(signed_now?).to be(true)
  end

  it 'follows the own preference when the other row is newer' do
    prefer(account, 'single')
    prefer(other_account, 'multiple')

    expect(signed_now?).to be(false)
  end

  it 'follows the own preference when an older row says the opposite' do
    prefer(other_account, 'multiple')
    prefer(account, 'single')

    expect(signed_now?).to be(false)
  end
end
