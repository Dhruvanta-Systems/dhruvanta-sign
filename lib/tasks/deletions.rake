# frozen_string_literal: true

namespace :deletions do
  desc 'Write the list of permanent deletions to a file (NEW_LIST=true creates it the first time)'
  task :export, [:path] => :environment do |_, args|
    path = args[:path].presence || DeletionList.file || abort('Give the path of the list.')
    list = DeletionList.export(path, create: ENV['NEW_LIST'] == 'true',
                                     replace_lost: ENV['REPLACE_LOST_LIST'] == 'true')

    puts "lines=#{list.entries.size} covers_from=#{list.covers_from} complete_until=#{list.complete_until}"
  end

  desc 'After a restore: delete again what the list, and optionally the last log lines, say was deleted'
  task :apply, %i[path log] => :environment do |_, args|
    path = args[:path].presence || DeletionList.file || abort('Give the path of the list.')
    list, result, skipped = DeletionList.apply(path, log: args[:log].presence,
                                                     accept_list: ENV['ACCEPT_LIST'] == 'true',
                                                     allow_reused_ids: ENV['ALLOW_REUSED_IDS'] == 'true',
                                                     keep: ENV['KEEP'].to_s.split(','),
                                                     delete: ENV['DELETE'].to_s.split(','))

    puts "deleted=#{result.deleted.size} already_gone=#{result.gone.size} reused_ids=#{result.reused.size} " \
         "accepted=#{result.accepted.size} kept=#{result.kept.size} loose_files=#{result.files} " \
         "other_log_lines=#{skipped}"
    puts "covers_from=#{list.covers_from} complete_until=#{list.complete_until}"

    result.kept.each { |entry| puts "KEPT #{entry.name}: something that is not on the list belongs to it." }

    if result.kept.any?
      abort('The app stays closed. Decide for each kept item: run again with KEEP=<items> to leave it, or ' \
            'DELETE=<items> to delete it with everything in it (for example KEEP=user:3 DELETE=template:12,account:7).')
    end
  end
end
