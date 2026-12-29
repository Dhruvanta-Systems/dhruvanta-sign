# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DocumentMetadatas::RemoveLeftovers do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, attachment_count: 0) }
  let(:other_account) { create(:user).account }

  # Attaches a file of its own and returns its checksum.
  def attach(record, name)
    record.public_send(name).attach(io: StringIO.new(SecureRandom.hex), filename: 'document.pdf')

    ActiveStorage::Blob.order(:id).last.checksum
  end

  def store_text(checksum, owner = account)
    DocumentMetadata.create!(account: owner, blob_checksum: checksum, text_runs: { '0' => [] })
  end

  def create_submission(owner = account)
    submission = create(:submission, :with_submitters, template:, created_by_user: user)
    submission.update!(account: owner)
    submission
  end

  def create_dynamic_version
    document = DynamicDocument.create!(template:, uuid: SecureRandom.uuid, body: '<p>text</p>')

    DynamicDocumentVersion.create!(dynamic_document: document, sha1: document.sha1)
  end

  def kept?(text)
    described_class.call

    DocumentMetadata.exists?(text.id)
  end

  it 'removes a text whose file is gone, and has nothing to do the second time' do
    leftover = store_text('gone')
    live = store_text(attach(template, :documents))

    expect(described_class.call).to eq(checked: 2, removed: 1, left: 0)
    expect(DocumentMetadata.where(id: [leftover.id, live.id]).ids).to eq([live.id])

    expect(described_class.call).to eq(checked: 1, removed: 0, left: 0)
  end

  it 'has nothing to do without texts' do
    expect(described_class.call).to eq(checked: 0, removed: 0, left: 0)
  end

  it 'removes a text whose file row stayed without a document' do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('text'), filename: 'document.pdf')

    expect(kept?(store_text(blob.checksum))).to be(false)
  end

  it 'does not keep a text because another account has the same file' do
    checksum = attach(template, :documents)
    mine = store_text(checksum)
    theirs = store_text(checksum, other_account)

    described_class.call

    expect(DocumentMetadata.where(id: [mine.id, theirs.id]).ids).to eq([mine.id])
  end

  it 'works through all batches' do
    stub_const("#{described_class}::BATCH_SIZE", 2)
    live = store_text(attach(template, :documents))
    5.times { |index| store_text("gone#{index}") }

    expect(described_class.call).to eq(checked: 6, removed: 5, left: 0)
    expect(DocumentMetadata.sole).to eq(live)
  end

  describe 'keeps the text of' do
    it 'a template document, also when the template is archived' do
      text = store_text(attach(template, :documents))
      template.update!(archived_at: Time.current)

      expect(kept?(text)).to be(true)
    end

    it 'a submission document, also when the submission is archived' do
      submission = create_submission
      text = store_text(attach(submission, :documents))
      submission.update!(archived_at: Time.current)

      expect(kept?(text)).to be(true)
    end

    it 'a submitter document' do
      submitter = create_submission.submitters.first

      expect(kept?(store_text(attach(submitter, :documents)))).to be(true)
    end

    it 'a template document in the account of a submission made from it, and only there' do
      checksum = attach(template, :documents)
      create_submission(other_account)
      text = store_text(checksum, other_account)
      unrelated = store_text(checksum, create(:account))

      expect(kept?(text)).to be(true)
      expect(DocumentMetadata).not_to exist(unrelated.id)
    end

    it 'a dynamic document' do
      expect(kept?(store_text(attach(create_dynamic_version, :document)))).to be(true)
      expect(kept?(store_text(attach(create_dynamic_version.dynamic_document, :attachments)))).to be(true)
    end

    it 'a dynamic document in the account of a submission made from its template' do
      version = create_dynamic_version
      create_submission(other_account)

      expect(kept?(store_text(attach(version, :document), other_account))).to be(true)
      expect(kept?(store_text(attach(version.dynamic_document, :attachments), other_account))).to be(true)
    end

    it 'a file held by a kind of record it does not know' do
      expect(kept?(store_text(attach(user, :signature)))).to be(true)
    end
  end

  # A new kind of record with files must be looked at here; until then its texts are kept.
  it 'knows every kind of record with files' do
    Rails.application.eager_load!

    # ActiveStorage's own records hold preview images only.
    without_texts = %w[Account User ActiveStorage::Attachment ActiveStorage::Blob ActiveStorage::VariantRecord]
    models = ActiveRecord::Base.descendants.select do |model|
      model.name && model.try(:reflect_on_all_attachments).present?
    end

    expect(models.map(&:name) - without_texts).to match_array(described_class::HOLDERS.map(&:first).uniq)
  end
end
