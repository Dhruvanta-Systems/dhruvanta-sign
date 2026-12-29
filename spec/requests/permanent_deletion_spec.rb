# frozen_string_literal: true

require 'rails_helper'

# Every way to delete for good leaves a record; archiving does not.
RSpec.describe 'Permanent deletion' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, attachment_count: 0) }
  let!(:submission) { create(:submission, :with_submitters, template:, created_by_user: user) }
  let(:token) { { 'X-Auth-Token' => user.access_token.token } }

  def recorded
    DeletedRecord.order(:id).pluck(:record_type, :record_id)
  end

  it 'is recorded for a document deleted in the app' do
    sign_in(user)
    delete "/submissions/#{submission.id}", params: { permanently: true }

    expect(Submission).not_to exist(submission.id)
    expect(recorded).to eq([['submission', submission.id]])
  end

  it 'is recorded for a document deleted through the API' do
    delete "/api/submissions/#{submission.id}?permanently=true", headers: token

    expect(response).to have_http_status(:ok)
    expect(recorded).to eq([['submission', submission.id]])
  end

  it 'is recorded for a template deleted in the app' do
    sign_in(user)
    delete "/templates/#{template.id}", params: { permanently: true }

    expect(Template).not_to exist(template.id)
    expect(recorded).to eq([['submission', submission.id], ['template', template.id]])
  end

  it 'is recorded for a template deleted through the API' do
    delete "/api/templates/#{template.id}?permanently=true", headers: token

    expect(response).to have_http_status(:ok)
    expect(recorded).to eq([['submission', submission.id], ['template', template.id]])
  end

  it 'is not recorded for an archived document or template' do
    delete "/api/submissions/#{submission.id}", headers: token
    delete "/api/templates/#{template.id}", headers: token

    expect(submission.reload).to be_archived_at
    expect(DeletedRecord.count).to eq(0)
  end

  it 'is recorded for the empty account a person leaves by accepting an invitation, and not for the person' do
    invitation = AccountInvitation.invite!(account:, invited_by: user, email: 'guest@example.test', role: 'editor')
    guest = create(:user, account: create(:account), email: 'guest@example.test')
    old_account_id = guest.account_id

    invitation.accept!(guest, guest.email)

    expect(recorded).to eq([['account', old_account_id]])
    expect(guest.reload.account_id).to eq(account.id)
  end

  # `delete` skips the record, so the four models must never be deleted that way.
  it 'never uses delete or delete_all on the recorded models' do
    calls = /(?<!['"])\b(?:Submission|Template|User|Account)\b(?!['"])[^#\n]*\.(?:delete|delete_all|delete_by)\b/
    variables = /\b(?:submissions?|templates?|users?|accounts?)\.(?:delete|delete_all|delete_by)\b/

    found = Rails.root.glob('{app,lib}/**/*.{rb,rake}').flat_map do |path|
      path.readlines.grep(calls) + path.readlines.grep(variables)
    end

    expect(found).to eq([])
  end
end
