# frozen_string_literal: true

require 'digest'

# The list of permanent deletions, kept in a file outside the database, so that a restored
# backup cannot bring a deleted document back.
#
#   DELETION_LIST_FILE    path of the list. When set, the app and the worker do not start while the
#                         list is missing or damaged, or names a deletion this database does not know.
#   DELETION_RECORD_DAYS  how long a deletion is remembered (default 90). Longer than any backup is kept.
#
# The file is text, with tabs between the fields and times in UTC:
#
#   deletion-list 1  covers-from  <time>
#   submission  <id>  <created at>  <deleted at>
#   end  <number of lines>  complete-until  <time>  <SHA-256 of everything before this field>
module DeletionList
  Error = Class.new(StandardError)

  # Times are kept as text: comparing them never depends on how a database rounds.
  Entry = Data.define(:record_type, :record_id, :record_created_at, :deleted_at) do
    def key
      [record_type, record_id, record_created_at]
    end

    def expired?(keep_from)
      deleted_at < keep_from
    end
  end

  List = Data.define(:covers_from, :complete_until, :entries)

  LOG_EVENT = 'record_removed_for_good'
  RECORD_TYPES = %w[submission template user account].freeze

  TIME = /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z/
  FIRST_LINE = /\Adeletion-list 1\tcovers-from\t(#{TIME})\z/
  ENTRY_LINE = /\A(#{RECORD_TYPES.join('|')})\t(\d{1,19})\t(#{TIME})\t(#{TIME})\z/
  LAST_LINE = /\Aend\t(\d+)\tcomplete-until\t(#{TIME})\t\z/

  module_function

  def file
    ENV['DELETION_LIST_FILE'].presence
  end

  def stamp(time)
    time.to_time.getutc.iso8601(6)
  end

  # Raises unless the list is whole: a cut or changed list must never pass for a short one.
  def read(path)
    text = File.binread(path)
    body = text[0...-65]

    unless text.end_with?("\n") && body && text[-65...-1] == Digest::SHA256.hexdigest(body)
      raise Error, 'The deletion list is damaged or cut.'
    end

    parse(body)
  rescue SystemCallError => e
    raise Error, "The deletion list cannot be read (#{e.class.name.demodulize})."
  end

  def write(path, list)
    body = [
      "deletion-list 1\tcovers-from\t#{list.covers_from}\n",
      *list.entries.map { |entry| "#{entry.to_h.values.join("\t")}\n" },
      "end\t#{list.entries.size}\tcomplete-until\t#{list.complete_until}\t"
    ].join

    replace_file(path, "#{body}#{Digest::SHA256.hexdigest(body)}\n")
  end

  # Writes this database's deletions to the file. It stops when the file knows a deletion that the
  # database does not: that database was restored, and its shorter list must not replace the good one.
  # For the same reason a missing file is only created on request.
  def export(path, create: false)
    old = read(path) if File.exist?(path) || !create
    now = stamp(Time.current)
    keep_from = stamp(DeletedRecord.keep_from)

    if old && unknown_entries(old).any?
      raise Error, 'The deletion list names deletions this database does not know. Apply the list first.'
    end

    entries = recorded_entries.reject { |entry| entry.expired?(keep_from) }
    list = List.new(covers_from: [old&.covers_from || now, keep_from].max, complete_until: now, entries:)

    write(path, list)

    list
  end

  # The start check. Only a missing or damaged list, or an unknown deletion, stops the start; an
  # old list does not. Rake tasks serve nobody and are let through: they repair the database.
  def verify_start!
    return if file.nil? || rake_task?

    unknown = unknown_entries(read(file)).size

    return if unknown.zero?

    raise Error, "The deletion list names #{unknown} deletion(s) this database does not know, so it looks like " \
                 'a restored backup. Run `bin/rails deletions:apply` first.'
  end

  # Deletions named in the app's own log lines (see RecordsDeletion), for the last moments
  # before a loss that the list does not cover.
  def entries_from_log(path)
    File.foreach(path, encoding: 'BINARY').filter_map do |line|
      next unless line.include?(LOG_EVENT)

      fields = JSON.parse(line[/\{.*\}/m].to_s).values_at(*Entry.members.map(&:to_s))

      parse_entry(fields.join("\t"))
    rescue JSON::ParserError
      raise Error, 'A deletion in the log file cannot be read.'
    end
  rescue SystemCallError => e
    raise Error, "The log file cannot be read (#{e.class.name.demodulize})."
  end

  def unknown_entries(list)
    keep_from = stamp(DeletedRecord.keep_from)
    known = recorded_entries.to_set(&:key)

    list.entries.reject { |entry| entry.expired?(keep_from) || known.include?(entry.key) }
  end

  def recorded_entries
    DeletedRecord.order(:id).map do |record|
      Entry.new(record_type: record.record_type, record_id: record.record_id,
                record_created_at: stamp(record.record_created_at), deleted_at: stamp(record.deleted_at))
    end
  end

  def rake_task?
    defined?(Rake.application) && Rake.application.top_level_tasks.any?
  end

  def parse(body)
    first, *lines, last = body.split("\n", -1)

    covers_from = first.to_s[FIRST_LINE, 1]
    count, complete_until = LAST_LINE.match(last.to_s)&.captures

    unless covers_from && count.to_i == lines.size && complete_until
      raise Error, 'The deletion list is damaged or cut.'
    end

    List.new(covers_from:, complete_until:, entries: lines.map { |line| parse_entry(line) })
  end

  def parse_entry(line)
    type, id, record_created_at, deleted_at = ENTRY_LINE.match(line)&.captures

    raise Error, 'A line of the deletion list cannot be read.' unless type

    Entry.new(record_type: type.encode('UTF-8'), record_id: id.to_i, record_created_at:, deleted_at:)
  end

  # Readers see the old file or the new one, never a half written one.
  def replace_file(path, text)
    temporary = "#{path}.new"

    File.open(temporary, 'wb', 0o644) do |file|
      file.write(text)
      file.fsync
    end

    File.rename(temporary, path)
  end
end
