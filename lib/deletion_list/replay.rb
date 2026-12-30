# frozen_string_literal: true

module DeletionList
  # Deletes again, in a restored database, what the list says was deleted. It can be repeated: a
  # line enters the table in the same transaction as its delete, and a mark in the table keeps
  # the start check closed until a run has settled every line and removed every loose file.
  #
  # It removes only what is itself on the list. A parent that would take an unlisted document,
  # template or user along is kept (a user can have moved to another account before the old
  # account was deleted; in an older copy that user is still inside). Someone then decides for
  # each kept item, by its name such as `template:12`: `keep` leaves it, `delete` removes it with
  # everything in it. Until then the app stays closed.
  class Replay
    Result = Data.define(:deleted, :gone, :reused, :accepted, :kept, :files)

    def initialize(entries, allow_reused_ids: false, keep: [], delete: [])
      @entries = entries.uniq(&:key)
      @allow_reused_ids = allow_reused_ids
      @keep = keep
      @delete = delete
      @outcomes = { deleted: [], gone: [], reused: [] }
    end

    def call
      DeletedRecord.open_replay

      refuse_reused_ids! unless @allow_reused_ids

      waiting = without_file_jobs { delete_all_listed }
      files = remove_loose_files
      accepted, kept = waiting.partition { |entry| @keep.include?(entry.name) }

      finish(accepted) if kept.empty?

      Result.new(**@outcomes, accepted:, kept:, files:)
    end

    private

    # Two rows with one id but different creation times: the list belongs to another database,
    # or this one gave the id out again. Someone has to look before anything is deleted.
    def refuse_reused_ids!
      count = @entries.count { |entry| (row = find(entry)) && !same_row?(row, entry) }

      return if count.zero?

      raise Error, "#{count} id(s) on the list belong to other rows here. Nothing was deleted. Check that this is " \
                   'the right list; then run again with ALLOW_REUSED_IDS=true, which leaves those rows alone.'
    end

    def finish(accepted)
      ApplicationRecord.transaction do
        accepted.each { |entry| record(entry) }
        DeletedRecord.close_replay
      end
    end

    # All files without a document, also those a backup caught between the delete of the document
    # and the job that removes the file. Returns how many went.
    def remove_loose_files
      ActiveStorage::Blob.unattached.find_each.count { |blob| remove_loose_file(blob) }
    end

    # The row goes first: a file that was attached meanwhile raises there and is kept. A storage
    # error brings the row back for the next run.
    def remove_loose_file(blob)
      ActiveStorage::Blob.transaction(requires_new: true) do
        blob.destroy!
        blob.delete
      end

      true
    rescue ActiveRecord::InvalidForeignKey
      false
    end

    # A parent can come before a child that has to go first, so go round until nothing moves.
    def delete_all_listed
      waiting = @entries

      loop do
        before = waiting.size
        waiting = waiting.reject { |entry| handle(entry) }

        break if waiting.empty? || waiting.size == before
      end

      waiting
    end

    # True when the entry is settled.
    def handle(entry)
      outcome = ApplicationRecord.transaction(requires_new: true) { settle(entry) }

      @outcomes[outcome] << entry if outcome
    rescue ActiveRecord::InvalidForeignKey
      false
    end

    def settle(entry)
      row = find(entry)
      outcome = outcome_for(row, entry)

      return if outcome.nil?

      record(entry)
      row.destroy! if outcome == :deleted

      outcome
    end

    def outcome_for(row, entry)
      return :gone if row.nil?
      return :reused unless same_row?(row, entry)

      :deleted if @delete.include?(entry.name) || !takes_others_along?(row)
    end

    def record(entry)
      DeletedRecord.add(
        record_type: entry.record_type,
        record_id: entry.record_id,
        record_created_at: Time.iso8601(entry.record_created_at),
        deleted_at: Time.iso8601(entry.deleted_at)
      )
    end

    def find(entry)
      model = { 'submission' => Submission, 'template' => Template, 'user' => User, 'account' => Account }

      model.fetch(entry.record_type).find_by(id: entry.record_id)
    end

    def same_row?(row, entry)
      DeletionList.stamp(row.created_at) == entry.record_created_at
    end

    # Listed children are deleted before their parent, so whatever is left is not on the list.
    def takes_others_along?(row)
      case row
      when Template then Submission.exists?(template_id: row.id)
      when User then user_owns_documents?(row)
      when Account then [User, Template, Submission].any? { |model| model.exists?(account_id: row.id) }
      else false
      end
    end

    def user_owns_documents?(user)
      Submission.exists?(created_by_user_id: user.id) || Template.exists?(author_id: user.id) ||
        Template.exists?(folder_id: folder_ids(user))
    end

    # The user's folders and everything below them: they go with the user, templates included.
    def folder_ids(user)
      ids = TemplateFolder.where(author_id: user.id).ids
      level = ids

      until level.empty?
        level = TemplateFolder.where(parent_folder_id: level).ids - ids
        ids += level
      end

      ids
    end

    # Accepts the jobs that remove files and does nothing: remove_loose_files does their work.
    class NoJobsAdapter < ActiveJob::QueueAdapters::AbstractAdapter
      def enqueue(_job); end

      def enqueue_at(_job, _timestamp); end
    end

    private_constant :NoJobsAdapter

    def without_file_jobs
      adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = NoJobsAdapter.new

      yield
    ensure
      ActiveJob::Base.queue_adapter = adapter
    end
  end
end
