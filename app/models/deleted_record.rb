# frozen_string_literal: true

# == Schema Information
#
# Table name: deleted_records
#
#  id                :bigint           not null, primary key
#  deleted_at        :datetime         not null
#  record_created_at :datetime         not null
#  record_type       :string           not null
#  record_id         :bigint           not null
#
# Indexes
#
#  index_deleted_records_on_deleted_at  (deleted_at)
#  index_deleted_records_on_record      (record_type,record_id,record_created_at) UNIQUE
#

# What was deleted for good: ids and times only, never a name or a text. It lets a restored
# backup delete the same things again (see DeletionList). The creation time belongs to the key
# because a restored database gives ids out a second time.
class DeletedRecord < ApplicationRecord
  DEFAULT_DAYS = 90

  class << self
    # Takes part in the caller's transaction: no delete without its record, no record without its
    # delete. A record that is already there is kept (two deletes of one row can overlap).
    def add(record_type:, record_id:, record_created_at:, deleted_at: Time.current)
      remove_expired

      insert({ record_type:, record_id:, record_created_at:, deleted_at: })
    end

    # Records from before this time are no longer needed: no backup is that old.
    def keep_from
      days = Integer(ENV['DELETION_RECORD_DAYS'].to_s, 10, exception: false)

      (days&.positive? ? days : DEFAULT_DAYS).days.ago
    end

    private

    # At most once a day in each process.
    def remove_expired
      return if @expired_removed_at&.after?(1.day.ago)

      @expired_removed_at = Time.current

      where(deleted_at: ...keep_from).delete_all
    end
  end
end
