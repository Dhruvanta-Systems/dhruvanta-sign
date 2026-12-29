# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# The rows here stand for a restored copy: they exist, and the list says they were deleted.
RSpec.describe DeletionList::Replay do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, attachment_count: 0) }

  def create_submission(**)
    create(:submission, :with_submitters, template:, created_by_user: user, **)
  end

  def entry(record, created_at: record.reload.created_at)
    DeletionList::Entry.new(record_type: record.model_name.singular, record_id: record.id,
                            record_created_at: DeletionList.stamp(created_at),
                            deleted_at: DeletionList.stamp(1.hour.ago))
  end

  def replay(*entries, **)
    described_class.new(entries, **).call
  end

  def counts(result)
    result.to_h.except(:files).transform_values(&:size)
  end

  it 'deletes what is listed, leaves the rest, and deletes nothing the second time' do
    listed = create_submission
    other = create_submission
    entries = [entry(listed)]

    expect(counts(replay(*entries))).to include(deleted: 1, gone: 0, reused: 0, kept: 0)
    expect(Submission.where(id: [listed.id, other.id]).ids).to eq([other.id])
    expect(DeletedRecord.deletions.sole.deleted_at).to be_within(1.minute).of(1.hour.ago)

    expect(counts(replay(*entries))).to include(deleted: 0, gone: 1, reused: 0, kept: 0)
    expect(DeletedRecord.deletions.count).to eq(1)
  end

  it 'removes the files right away, without a worker' do
    submission = create_submission
    submission.documents.attach(io: StringIO.new('signed'), filename: 'signed.txt')
    blob = submission.documents.first.blob
    adapter = ActiveJob::Base.queue_adapter

    replay(entry(submission))

    expect(ActiveStorage::Blob).not_to exist(blob.id)
    expect(blob.service).not_to exist(blob.key)
    expect(ActiveJob::Base.queue_adapter).to eq(adapter)
  end

  it 'removes files whose document was already gone when the backup was made' do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('signed'), filename: 'signed.txt')
    submission = create_submission
    submission.documents.attach(io: StringIO.new('other'), filename: 'other.txt')

    expect(replay.files).to be >= 1

    expect(ActiveStorage::Blob).not_to exist(blob.id)
    expect(blob.service).not_to exist(blob.key)
    expect(submission.documents.first.download).to eq('other')
  end

  it 'keeps the file of a row that was attached after it was picked' do
    submission = create_submission
    submission.documents.attach(io: StringIO.new('signed'), filename: 'signed.txt')
    blob = submission.documents.first.blob
    allow(ActiveStorage::Blob).to receive(:unattached).and_return(ActiveStorage::Blob.where(id: blob.id))

    expect(replay.files).to eq(0)

    expect(ActiveStorage::Blob).to exist(blob.id)
    expect(blob.download).to eq('signed')
  end

  it 'stays closed when a file cannot be removed, and removes it with the next run' do
    submission = create_submission
    submission.documents.attach(io: StringIO.new('signed'), filename: 'signed.txt')
    blob = submission.documents.first.blob
    entries = [entry(submission)]
    allow(ActiveStorage::Blob.service).to receive(:delete).and_raise(Errno::EACCES)

    expect { replay(*entries) }.to raise_error(Errno::EACCES)
    expect(DeletedRecord).to be_replay_open
    expect(ActiveStorage::Blob).to exist(blob.id)

    allow(ActiveStorage::Blob.service).to receive(:delete).and_call_original
    replay(*entries)

    expect(DeletedRecord).not_to be_replay_open
    expect(blob.service).not_to exist(blob.key)
  end

  it 'sends no e-mail and no webhook' do
    create(:webhook_url, account:)
    submission = create_submission
    Sidekiq::Worker.clear_all

    expect { replay(entry(submission), entry(template)) }.not_to change(ActionMailer::Base.deliveries, :count)
    expect(Sidekiq::Worker.jobs).to be_empty
  end

  describe 'an id that was given out again' do
    let(:submission) { create_submission }
    let(:other) { create_submission }
    let(:reused) { entry(submission, created_at: 1.year.ago) }

    it 'stops before anything is deleted' do
      expect { replay(entry(other), reused) }.to raise_error(DeletionList::Error, /Nothing was deleted/)

      expect(Submission.where(id: [submission.id, other.id]).count).to eq(2)
      expect(DeletedRecord.deletions.count).to eq(0)
    end

    it 'leaves the newer row alone when told to go on' do
      expect(counts(replay(entry(other), reused, allow_reused_ids: true))).to include(deleted: 1, reused: 1)

      expect(Submission.where(id: [submission.id, other.id]).ids).to eq([submission.id])
    end
  end

  describe 'a parent with something that is not on the list' do
    it 'keeps a template with an unlisted document' do
      listed = create_submission
      unlisted = create_submission

      result = replay(entry(listed), entry(template))

      expect(result.kept.map(&:record_type)).to eq(['template'])
      expect(Submission.where(id: [listed.id, unlisted.id]).ids).to eq([unlisted.id])
      expect(Template).to exist(template.id)
    end

    it 'keeps an account whose user moved out before it was deleted' do
      result = replay(entry(user.account))

      expect(counts(result)).to include(deleted: 0, kept: 1)
      expect(User).to exist(user.id)
    end

    it "keeps a user whose folder holds someone else's template" do
      folder = create(:template_folder, account:, author: user)
      subfolder = create(:template_folder, account:, author: create(:user, account:), parent_folder: folder)
      theirs = create(:template, account:, author: subfolder.author, folder: subfolder, attachment_count: 0)

      expect(counts(replay(entry(user)))).to include(deleted: 0, kept: 1)
      expect(Template).to exist(theirs.id)
    end
  end

  describe 'a decision about a kept item' do
    let!(:unlisted) { create_submission }
    let(:entries) { [entry(template), entry(user)] }
    let(:names) { entries.map(&:name) }

    it 'is needed for every item before the app opens' do
      expect(replay(*entries).kept.map(&:name)).to eq(names)
      expect(DeletedRecord).to be_replay_open
      expect(DeletedRecord.deletions).to be_empty

      expect(replay(*entries, keep: names.first(1)).kept.map(&:name)).to eq(names.last(1))
      expect(DeletedRecord).to be_replay_open
    end

    it 'can leave the items' do
      expect(replay(*entries, keep: names).accepted.map(&:name)).to eq(names)

      expect(DeletedRecord).not_to be_replay_open
      expect(DeletedRecord.deletions.count).to eq(2)
      expect(Submission).to exist(unlisted.id)
    end

    it 'can delete an item with everything in it' do
      expect(counts(replay(*entries, delete: names.first(1)))).to include(deleted: 2, kept: 0)

      expect(DeletedRecord).not_to be_replay_open
      expect(Submission).not_to exist(unlisted.id)
      expect(DeletedRecord.deletions.pluck(:record_type)).to match_array(%w[submission template user])
    end
  end

  it 'deletes a whole account in any order of the lines' do
    submission = create_submission
    entries = [account, user, template, submission].map { |record| entry(record) }

    expect(counts(replay(*entries))).to include(deleted: 4, gone: 0, reused: 0, kept: 0)
    expect(Account).not_to exist(account.id)
  end

  it 'stays closed after a run that broke off, and the next run finishes' do
    first = create_submission
    second = create_submission
    list = DeletionList::List.new(installation: 1, covers_from: '', complete_until: '',
                                  entries: [entry(first), entry(second)])
    broken = true

    allow(DeletedRecord).to receive(:add).and_wrap_original do |original, **attributes|
      raise 'broken off' if broken && attributes[:record_id] == second.id

      original.call(**attributes)
    end

    expect { replay(*list.entries) }.to raise_error('broken off')
    expect(DeletedRecord).to be_replay_open
    expect(Submission.where(id: [first.id, second.id]).ids).to eq([second.id])
    expect(DeletionList.unknown_entries(list)).to eq([list.entries.last])

    broken = false
    expect(counts(replay(*list.entries))).to include(deleted: 1, gone: 1)
    expect(DeletedRecord).not_to be_replay_open
    expect(DeletionList.unknown_entries(list)).to be_empty
  end

  describe 'the tasks' do
    let(:dir) { Pathname(Dir.mktmpdir) }
    let(:path) { dir.join('list.txt').to_s }

    before { Rails.application.load_tasks unless Rake::Task.task_defined?('deletions:apply') }

    after { dir.rmtree }

    def run_task(name, *)
      Rake::Task[name].reenable
      Rake::Task[name].invoke(*)
    end

    it 'apply fails while something is kept' do
      create_submission
      list = DeletionList.export(path, create: true)
      DeletionList.write(path, list.with(entries: [entry(template)]))

      status = nil
      failing_run = lambda do
        run_task('deletions:apply', path)
      rescue SystemExit => e
        status = e.status
      end

      expect(&failing_run).to output(/KEPT template:#{template.id}/).to_stdout
      expect(status).to eq(1)

      with_env('KEEP' => "template:#{template.id}") do
        expect { run_task('deletions:apply', path) }.to output(/accepted=1 kept=0/).to_stdout
      end
    end

    it 'apply a list and the last log lines, and the start check opens' do
      from_list = create_submission
      from_log = create_submission
      fields = { event: DeletionList::LOG_EVENT, **entry(from_log).to_h }
      dir.join('app.log').write("#{fields.to_json}\n")
      now = DeletionList.stamp(Time.current)
      list = DeletionList::List.new(installation: 1, covers_from: now, complete_until: now,
                                    entries: [entry(from_list)])
      DeletedRecord.adopt_installation(1)
      DeletionList.write(path, list)

      with_env('DELETION_LIST_FILE' => path) do
        expect { DeletionList.verify_start! }.to raise_error(DeletionList::Error)
        expect { run_task('deletions:apply', path, dir.join('app.log').to_s) }
          .to output(/deleted=2 already_gone=0 .*kept=0 .*other_log_lines=0\n.*complete_until=#{now}/).to_stdout
        expect { DeletionList.verify_start! }.not_to raise_error
        expect { run_task('deletions:export') }.to output(/lines=2/).to_stdout
      end

      expect(Submission.where(id: [from_list.id, from_log.id])).to be_empty
      expect(DeletionList.read(path).entries.size).to eq(2)
    end
  end
end
