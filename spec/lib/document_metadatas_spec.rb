# frozen_string_literal: true

require 'rails_helper'

describe DocumentMetadatas do
  let(:account) { create(:account) }
  let(:template) { create(:template, account:, author: create(:user, account:)) }
  let(:document) { template.documents_attachments.first }

  def stored_text(account_id)
    DocumentMetadata.where(account_id:, blob_checksum: document.blob.checksum)
  end

  before { described_class.find_or_create_for_document(document, account_id: account.id) }

  it 'removes the stored text of a document together with the document' do
    expect(stored_text(account.id).sole.text_runs.to_json).to include('"text"')

    template.destroy!

    expect(stored_text(account.id)).to be_empty
  end

  it 'leaves the text of another account that holds its own copy of the file' do
    other = create(:account)
    copy = create(:template, account: other, author: create(:user, account: other)).documents_attachments.first
    described_class.find_or_create_for_document(copy, account_id: other.id)

    template.destroy!

    expect(stored_text(other.id).count).to eq(1)
  end

  it 'removes the text stored by an account the template was shared with' do
    other = create(:account)
    TemplateSharing.find_or_create_by!(template:, account: other, ability: :manage)
    described_class.find_or_create_for_document(document, account_id: other.id)

    template.destroy!

    expect(stored_text(other.id)).to be_empty
    expect(stored_text(account.id)).to be_empty
  end

  it 'builds the text again when another copy of the file is opened' do
    copy = create(:template, account:, author: template.author).documents_attachments.first
    expect(copy.blob.checksum).to eq(document.blob.checksum)

    template.destroy!

    expect(described_class.find_or_create_for_document(copy, account_id: account.id).text_runs).to be_present
  end
end
