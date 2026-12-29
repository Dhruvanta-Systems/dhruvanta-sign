# frozen_string_literal: true

# Records the permanent deletion of a row, in the transaction that deletes it. It sits in the
# model, so pages, the API and deletes that come with a parent are all covered. `delete` and
# `delete_all` skip it: never use them on these models.
module RecordsDeletion
  extend ActiveSupport::Concern

  included do
    after_destroy :record_deletion, if: :id?
    after_destroy_commit :log_deletion
  end

  private

  def record_deletion
    DeletedRecord.add(record_type: model_name.singular, record_id: id, record_created_at: created_at)
  end

  # A second trace outside the database, for the last moments that a copied list can miss.
  def log_deletion
    Rails.logger.info(
      ServiceAuth::LogSafe.line(event: DeletionList::LOG_EVENT, record_type: model_name.singular, record_id: id,
                                record_created_at: DeletionList.stamp(created_at),
                                deleted_at: DeletionList.stamp(Time.current))
    )
  end
end
