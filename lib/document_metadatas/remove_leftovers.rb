# frozen_string_literal: true

module DocumentMetadatas
  # The stored text of a document is a cache of its file. It goes with the document (see
  # `delete_document_text` on the attachment); this removes what earlier versions left behind and
  # what a read during a delete can write back. A text removed by mistake costs nothing: it is
  # built again when the document is opened.
  module RemoveLeftovers
    BATCH_SIZE = 500

    # Who holds a file, and whose account may have its text. The text is stored under the account
    # of the template or of the submission it was opened from, and a submission can use a
    # template of another account.
    HOLDERS = [
      ['Template', 'templates.account_id',
       'JOIN templates ON templates.id = active_storage_attachments.record_id'],
      ['Submission', 'submissions.account_id',
       'JOIN submissions ON submissions.id = active_storage_attachments.record_id'],
      ['Submitter', 'submitters.account_id',
       'JOIN submitters ON submitters.id = active_storage_attachments.record_id'],
      ['DynamicDocumentVersion', 'templates.account_id',
       'JOIN dynamic_document_versions ON dynamic_document_versions.id = active_storage_attachments.record_id ' \
       'JOIN dynamic_documents ON dynamic_documents.id = dynamic_document_versions.dynamic_document_id ' \
       'JOIN templates ON templates.id = dynamic_documents.template_id'],
      ['DynamicDocument', 'templates.account_id',
       'JOIN dynamic_documents ON dynamic_documents.id = active_storage_attachments.record_id ' \
       'JOIN templates ON templates.id = dynamic_documents.template_id'],
      ['Template', 'submissions.account_id',
       'JOIN submissions ON submissions.template_id = active_storage_attachments.record_id'],
      ['DynamicDocumentVersion', 'submissions.account_id',
       'JOIN dynamic_document_versions ON dynamic_document_versions.id = active_storage_attachments.record_id ' \
       'JOIN dynamic_documents ON dynamic_documents.id = dynamic_document_versions.dynamic_document_id ' \
       'JOIN submissions ON submissions.template_id = dynamic_documents.template_id'],
      ['DynamicDocument', 'submissions.account_id',
       'JOIN dynamic_documents ON dynamic_documents.id = active_storage_attachments.record_id ' \
       'JOIN submissions ON submissions.template_id = dynamic_documents.template_id']
    ].freeze

    module_function

    # @return [Hash] numbers only: texts looked at, removed, and still without a file afterwards
    def call
      checked = 0
      removed = 0

      each_batch do |texts|
        checked += texts.size
        removed += DocumentMetadata.where(id: leftovers(texts).map(&:id)).delete_all
      end

      left = 0
      each_batch { |texts| left += leftovers(texts).size }

      { checked:, removed:, left: }
    end

    def each_batch(&)
      DocumentMetadata.select(:id, :account_id, :blob_checksum).find_in_batches(batch_size: BATCH_SIZE, &)
    end

    def leftovers(texts)
      left = HOLDERS.reduce(texts) do |rest, (record_type, account_column, joins)|
        held = held_files(rest, record_type, account_column, joins)

        rest.reject { |text| held.include?([text.account_id, text.blob_checksum]) }
      end

      held = otherwise_held_checksums(left)

      left.reject { |text| held.include?(text.blob_checksum) }
    end

    def held_files(texts, record_type, account_column, joins)
      return Set.new if texts.empty?

      files_of(texts).joins(joins)
                     .where(record_type:, account_column => texts.map(&:account_id).uniq)
                     .distinct.pluck(account_column, 'active_storage_blobs.checksum').to_set
    end

    # A file held by any other kind of record keeps its text in every account: better too much
    # than a kind this list does not know.
    def otherwise_held_checksums(texts)
      return Set.new if texts.empty?

      files_of(texts).where.not(record_type: HOLDERS.map(&:first).uniq)
                     .distinct.pluck('active_storage_blobs.checksum').to_set
    end

    def files_of(texts)
      ActiveStorage::Attachment.joins(:blob)
                               .where(active_storage_blobs: { checksum: texts.map(&:blob_checksum).uniq })
    end
  end
end
