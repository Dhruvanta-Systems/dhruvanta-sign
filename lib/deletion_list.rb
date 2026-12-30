# frozen_string_literal: true

require 'digest'

# The list of permanent deletions, kept in a file outside the database, so that a restored
# backup cannot bring a deleted document back.
#
#   DELETION_LIST_FILE    path of the list. When set, the app and the worker do not start while the
#                         list is missing, damaged or from another installation, or names a deletion
#                         this database does not know.
#   DELETION_RECORD_DAYS  how long a deletion is remembered (default 90). Longer than any backup is kept.
#
# The file is text, with tabs between the fields and times in UTC:
#
#   deletion-list 1  installation  <random number>  covers-from  <time>
#   submission  <id>  <created at>  <deleted at>
#   end  <number of lines>  complete-until  <time>  <SHA-256 of everything before this field>
#
# The SHA-256 finds damage. It does not protect against a person who may write the file.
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

    def name
      "#{record_type}:#{record_id}"
    end
  end

  List = Data.define(:installation, :covers_from, :complete_until, :entries)

  LOG_EVENT = 'record_removed_for_good'
  RECORD_TYPES = %w[submission template user account].freeze

  # How the app's own log line begins (see RecordsDeletion). A request cannot make a line begin so:
  # what a request sends is quoted inside another object.
  LOG_START = %({"event":"#{LOG_EVENT}","record_type":").freeze

  TIME = /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z/
  FIRST_LINE = /\Adeletion-list 1\tinstallation\t(\d{1,19})\tcovers-from\t(#{TIME})\z/
  ENTRY_LINE = /\A(#{RECORD_TYPES.join('|')})\t(\d{1,19})\t(#{TIME})\t(#{TIME})\z/
  LAST_LINE = /\Aend\t(\d+)\tcomplete-until\t(#{TIME})\t\z/

  DAMAGED = 'The deletion list is damaged or cut.'

  # A delete can be committed a while after its time was taken, so the end of a list is not exact.
  SLOW_DELETE = 1.hour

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
    whole = text.end_with?("\n") && body && text[-65...-1] == Digest::SHA256.hexdigest(body)

    raise Error, DAMAGED unless whole

    parse(body)
  rescue SystemCallError => e
    raise Error, "The deletion list cannot be read (#{e.class.name.demodulize})."
  end

  def write(path, list)
    body = [
      "deletion-list 1\tinstallation\t#{list.installation}\tcovers-from\t#{list.covers_from}\n",
      *list.entries.map { |entry| "#{entry.to_h.values.join("\t")}\n" },
      "end\t#{list.entries.size}\tcomplete-until\t#{list.complete_until}\t"
    ].join

    replace_file(path, "#{body}#{Digest::SHA256.hexdigest(body)}\n")
  end

  # Writes this database's deletions to the file. It stops when the file knows a deletion that the
  # database does not: that database was restored, and its shorter list must not replace the good one.
  # For the same reason a missing file is only created on request: `create` for the first list of
  # an installation, `replace_lost` for a later one.
  def export(path, create: false, replace_lost: false)
    refuse_unfinished_replay!

    old = read(path) if File.exist?(path) || !(create || replace_lost)

    # In one transaction: a first export that cannot write its file leaves no number behind.
    ApplicationRecord.transaction(requires_new: true) do
      old ? check_before_export(old) : start_installation(replace_lost:)

      write_recorded(path, old&.covers_from)
    end
  end

  # After a restore: deletes again what the list, and the log lines if given, say was deleted.
  # Returns the list, the result of the replay and the number of other log lines that name the event.
  def apply(path, log: nil, accept_list: false, **)
    list = read(path)
    logged, skipped = log ? entries_from_log(log) : [[], 0]

    accept_list ? DeletedRecord.adopt_installation(list.installation) : refuse_doubtful_list!(list)

    [list, Replay.new(list.entries + logged, **).call, skipped]
  end

  # The start check. An old list does not stop the start. Rake tasks serve nobody and are let
  # through: they repair the database.
  def verify_start!
    return if file.nil? || rake_task?

    list = read(file)

    refuse_other_installation!(list)
    refuse_unfinished_replay!
    refuse_unknown_entries!(list)
    refuse_left_out_entries!(list)
  end

  def refuse_unknown_entries!(list)
    unknown = unknown_entries(list).size

    return if unknown.zero?

    raise Error, "The deletion list names #{unknown} deletion(s) this database does not know, so it looks like " \
                 'a restored backup. Run `bin/rails deletions:apply` first.'
  end

  # An emptied or swapped list leaves out deletions from the very time it says it covers.
  def refuse_left_out_entries!(list)
    listed = list.entries.to_set(&:key)
    from = [list.covers_from, stamp(DeletedRecord.keep_from)].max
    until_time = stamp(Time.iso8601(list.complete_until) - SLOW_DELETE)
    left_out = recorded_entries.count do |entry|
      entry.deleted_at >= from && entry.deleted_at < until_time && listed.exclude?(entry.key)
    end

    return if left_out.zero?

    raise Error, "The deletion list leaves out #{left_out} deletion(s) that this database knows. It is not the list " \
                 'that was exported last.'
  end

  def refuse_other_installation!(list)
    return if list.installation == DeletedRecord.installation

    raise Error, 'The deletion list was not made by the installation this database belongs to, or the database is ' \
                 'older than the list.'
  end

  def refuse_doubtful_list!(list)
    refuse_other_installation!(list)

    raise Error, 'The deletion list is empty.' if list.entries.empty?
  rescue Error => e
    raise Error, "#{e.message} It is complete until #{list.complete_until}. Nothing was deleted. Look for the " \
                 'right list. If this is the right one, run again with ACCEPT_LIST=true.'
  end

  def refuse_unfinished_replay!
    return unless DeletedRecord.replay_open?

    raise Error, '`bin/rails deletions:apply` was started and has not finished. Run it again.'
  end

  def check_before_export(old)
    refuse_other_installation!(old)

    return if unknown_entries(old).empty?

    raise Error, 'The deletion list names deletions this database does not know. Apply the list first.'
  end

  # A new list starts a new installation number: a list begun after the old one was lost cannot
  # speak for backups made before.
  def start_installation(replace_lost:)
    if DeletedRecord.installation && !replace_lost
      raise Error, 'This database already had a deletion list. Bring back its newest copy. Only if every copy is ' \
                   'lost, run again with REPLACE_LOST_LIST=true.'
    end

    DeletedRecord.adopt_installation(SecureRandom.random_number(1..(2**62)))
  end

  def write_recorded(path, covers_from)
    DeletedRecord.remove_expired

    now = stamp(Time.current)
    keep_from = stamp(DeletedRecord.keep_from)
    entries = recorded_entries.reject { |entry| entry.expired?(keep_from) }
    list = List.new(installation: DeletedRecord.installation, covers_from: [covers_from || now, keep_from].max,
                    complete_until: now, entries:)

    write(path, list)

    list
  end

  # The deletions named in the app's own log lines, for the last moments before a loss that the
  # list does not cover, and the number of other lines that only contain the event's name.
  def entries_from_log(path)
    lines = File.foreach(path, encoding: 'BINARY').select { |line| line.include?(LOG_EVENT) }
    own = lines.filter_map { |line| own_log_text(line) }

    [own.map { |text| parse_log_text(text) }, lines.size - own.size]
  rescue SystemCallError => e
    raise Error, "The log file cannot be read (#{e.class.name.demodulize})."
  end

  # The app's own line, plain or as the message of a JSON log line (LOG_FORMATTER=json).
  def own_log_text(line)
    text = line[/\{.*/m].to_s

    return text if text.start_with?(LOG_START)

    message = JSON.parse(text)['msg']

    message if message.is_a?(String) && message.start_with?(LOG_START)
  rescue JSON::ParserError, EncodingError
    raise Error, 'A deletion in the log file is cut.' if text.include?(%("msg":#{LOG_START.to_json.chop}))
  end

  def parse_log_text(text)
    parse_entry(JSON.parse(text[/.*\}/m].to_s).values_at(*Entry.members.map(&:to_s)).join("\t"))
  rescue JSON::ParserError, EncodingError
    raise Error, 'A deletion in the log file is cut.'
  end

  def unknown_entries(list)
    keep_from = stamp(DeletedRecord.keep_from)
    known = recorded_entries.to_set(&:key)

    list.entries.reject { |entry| entry.expired?(keep_from) || known.include?(entry.key) }
  end

  def recorded_entries
    DeletedRecord.deletions.order(:id).map do |record|
      Entry.new(record_type: record.record_type, record_id: record.record_id,
                record_created_at: stamp(record.record_created_at), deleted_at: stamp(record.deleted_at))
    end
  end

  def rake_task?
    defined?(Rake.application) && Rake.application.top_level_tasks.any?
  end

  def parse(body)
    first, *lines, last = body.split("\n", -1)

    installation, covers_from = FIRST_LINE.match(first.to_s)&.captures
    count, complete_until = LAST_LINE.match(last.to_s)&.captures

    raise Error, DAMAGED unless covers_from && complete_until && count.to_i == lines.size

    List.new(installation: installation.to_i, covers_from:, complete_until:,
             entries: lines.map { |line| parse_entry(line) })
  end

  def parse_entry(line)
    type, id, record_created_at, deleted_at = ENTRY_LINE.match(line)&.captures

    raise Error, 'A line of the deletion list cannot be read.' unless type

    Entry.new(record_type: type.encode('UTF-8'), record_id: id.to_i, record_created_at:, deleted_at:)
  end

  # Readers see the old file or the new one, never a half written one.
  def replace_file(path, text)
    temporary = "#{path}.#{SecureRandom.hex(8)}"

    File.open(temporary, 'wb', 0o644) do |file|
      file.write(text)
      file.fsync
    end

    File.rename(temporary, path)
  ensure
    FileUtils.rm_f(temporary)
  end
end
