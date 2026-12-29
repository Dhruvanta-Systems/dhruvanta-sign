# frozen_string_literal: true

namespace :deletions do
  desc 'Write the list of permanent deletions to a file (NEW_LIST=true creates it the first time)'
  task :export, [:path] => :environment do |_, args|
    path = args[:path].presence || DeletionList.file || abort('Give the path of the list.')
    list = DeletionList.export(path, create: ENV['NEW_LIST'] == 'true')

    puts "lines=#{list.entries.size} covers_from=#{list.covers_from} complete_until=#{list.complete_until}"
  end

  desc 'After a restore: delete again what the list, and optionally the last log lines, say was deleted'
  task :apply, %i[path log] => :environment do |_, args|
    path = args[:path].presence || DeletionList.file || abort('Give the path of the list.')
    list = DeletionList.read(path)
    entries = list.entries + (args[:log].present? ? DeletionList.entries_from_log(args[:log]) : [])
    result = DeletionList::Replay.new(entries, allow_reused_ids: ENV['ALLOW_REUSED_IDS'] == 'true').call

    puts "deleted=#{result.deleted.size} already_gone=#{result.gone.size} reused_ids=#{result.reused.size} " \
         "kept=#{result.kept.size} unknown=#{DeletionList.unknown_entries(list).size}"
    puts "covers_from=#{list.covers_from} complete_until=#{list.complete_until}"

    result.kept.each do |entry|
      puts "KEPT #{entry.record_type} #{entry.record_id}: something that is not on the list belongs to it. Look at it."
    end
  end
end
