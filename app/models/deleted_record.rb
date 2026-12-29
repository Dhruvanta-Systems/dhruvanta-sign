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
#
# Two other kinds of row belong to the list and are never exported: 'installation' holds the
# random number of this installation in record_id, and 'replay' is there while a list is being applied.
class DeletedRecord < ApplicationRecord
  DEFAULT_DAYS = 90
  RECORD_TYPES = %w[submission template user account].freeze

  scope :deletions, -> { where(record_type: RECORD_TYPES) }

  class << self
    # Takes part in the caller's transaction: no delete without its record, no record without its
    # delete. A record that is already there is kept (two deletes of one row can overlap).
    def add(record_type:, record_id:, record_created_at:, deleted_at: Time.current)
      remove_expired unless @expired_removed_at&.after?(1.day.ago)

      insert({ record_type:, record_id:, record_created_at:, deleted_at: })
    end

    # Records from before this time are no longer needed: no backup is that old.
    def keep_from
      days = Integer(ENV['DELETION_RECORD_DAYS'].to_s, 10, exception: false)

      (days&.positive? ? days : DEFAULT_DAYS).days.ago
    end

    # Runs with every export, and at most once a day in each process with a new record.
    def remove_expired
      @expired_removed_at = Time.current

      deletions.where(deleted_at: ...keep_from).delete_all
    end

    def installation
      where(record_type: 'installation').pick(:record_id)
    end

    def adopt_installation(number)
      return if installation == number

      transaction do
        where(record_type: 'installation').delete_all
        add(record_type: 'installation', record_id: number, record_created_at: Time.current)
      end
    end

    def replay_open?
      exists?(record_type: 'replay')
    end

    def open_replay
      add(record_type: 'replay', record_id: 1, record_created_at: Time.utc(1970)) unless replay_open?
    end

    def close_replay
      where(record_type: 'replay').delete_all
    end
  end
end
