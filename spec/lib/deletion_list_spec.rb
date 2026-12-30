# frozen_string_literal: true

require 'rails_helper'
require 'open3'

RSpec.describe DeletionList do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:path) { dir.join('list.txt').to_s }

  after { dir.rmtree }

  def deleted(id, deleted_at: Time.current)
    DeletedRecord.add(record_type: 'submission', record_id: id, record_created_at: 1.year.ago, deleted_at:)
  end

  # The number of the installation is in every backup made since the list began.
  def restore_older_database
    DeletedRecord.deletions.delete_all
  end

  def verify
    with_env('DELETION_LIST_FILE' => path) { described_class.verify_start! }
  end

  describe '.export' do
    it 'writes a list that reads back the same' do
      deleted(1)
      deleted(2)

      list = described_class.export(path, create: true)

      expect(described_class.read(path)).to eq(list)
      expect(list.entries.map(&:record_id)).to eq([1, 2])
      expect(File.read(path).lines.first).to match(/\Adeletion-list 1\tinstallation\t\d+\tcovers-from\t\S+Z\n\z/)
    end

    it 'keeps the day the list began, adds new deletions and leaves no second file' do
      first = described_class.export(path, create: true)
      deleted(1)

      list = described_class.export(path)

      expect(list.covers_from).to eq(first.covers_from)
      expect(list.complete_until).to be > first.complete_until
      expect(list.entries.size).to eq(1)
      expect(dir.children.size).to eq(1)
    end

    it 'does not replace the list with the shorter one of a restored database' do
      deleted(1)
      described_class.export(path, create: true)
      restore_older_database
      before = File.binread(path)

      expect { described_class.export(path) }.to raise_error(described_class::Error, /Apply the list first/)
      expect(File.binread(path)).to eq(before)
    end

    it 'creates a missing list only on request' do
      expect { described_class.export(path) }.to raise_error(described_class::Error, /cannot be read/)
      expect(File).not_to exist(path)
    end

    it 'does not start a second list for a database that had one, unless every copy is lost' do
      first = described_class.export(path, create: true)
      File.delete(path)

      expect { described_class.export(path, create: true) }.to raise_error(described_class::Error, /already had/)
      expect(File).not_to exist(path)

      second = described_class.export(path, replace_lost: true)
      expect(second.installation).not_to eq(first.installation)
    end

    it 'can be repeated as a first export after the file could not be written' do
      expect { described_class.export(dir.join('missing/list.txt').to_s, create: true) }.to raise_error(Errno::ENOENT)
      expect(DeletedRecord.installation).to be_nil

      expect { described_class.export(path, create: true) }.not_to raise_error
    end

    it 'refuses the list of another installation' do
      described_class.export(path, create: true)
      DeletedRecord.adopt_installation(1)

      expect { described_class.export(path) }.to raise_error(described_class::Error, /not made by the installation/)
    end

    it 'removes old records from the database too, however often it ran today' do
      described_class.export(path, create: true)
      DeletedRecord.insert_all!([{ record_type: 'submission', record_id: 1, record_created_at: 1.year.ago,
                                   deleted_at: 91.days.ago }])

      described_class.export(path)

      expect(DeletedRecord.deletions).to be_empty
      expect(DeletedRecord.installation).to be_present
    end

    it 'does not write through a file that another export left behind' do
      dir.join('list.txt.new').write('left behind')
      described_class.export(path, create: true)

      expect(dir.join('list.txt.new').read).to eq('left behind')
    end

    it 'drops lines that no backup can need, and does not claim to cover that time' do
      travel_to(100.days.ago) { described_class.export(path, create: true) }
      deleted(1, deleted_at: 91.days.ago)
      deleted(2)

      list = described_class.export(path)

      expect(list.entries.map(&:record_id)).to eq([2])
      expect(Time.iso8601(list.covers_from)).to be_within(1.hour).of(90.days.ago)
    end
  end

  describe '.read' do
    before do
      deleted(1)
      deleted(2)
      described_class.export(path, create: true)
    end

    def with_new_checksum(body)
      File.binwrite(path, "#{body}#{Digest::SHA256.hexdigest(body)}\n")
    end

    it 'refuses a list that is cut, changed, empty or missing' do
      whole = File.binread(path)
      lines = whole.lines

      [whole[0...-1], whole[0, whole.size / 2], lines.first(2).join, (lines.first(2) + lines.last(1)).join,
       whole.sub("submission\t1\t", "submission\t9\t"), "#{whole}\n", ''].each do |text|
        File.binwrite(path, text)

        expect { described_class.read(path) }.to raise_error(described_class::Error)
      end

      File.delete(path)
      expect { described_class.read(path) }.to raise_error(described_class::Error)
    end

    it 'refuses a wrong count and an unknown line even with a matching checksum' do
      body = File.binread(path)[0...-65]

      with_new_checksum(body)
      expect(described_class.read(path).entries.size).to eq(2)

      with_new_checksum(body.sub("end\t2", "end\t3"))
      expect { described_class.read(path) }.to raise_error(described_class::Error)

      with_new_checksum(body.sub("submission\t1", "something\t1"))
      expect { described_class.read(path) }.to raise_error(described_class::Error)
    end
  end

  describe '.verify_start!' do
    it 'does nothing without the setting' do
      with_env('DELETION_LIST_FILE' => nil) { expect { described_class.verify_start! }.not_to raise_error }
      with_env('DELETION_LIST_FILE' => '') { expect { described_class.verify_start! }.not_to raise_error }
    end

    it 'lets a database start that knows every deletion, also one more than the list, and an old list' do
      deleted(1)
      travel_to(30.days.ago) { described_class.export(path, create: true) }
      deleted(2)

      expect { verify }.not_to raise_error
    end

    it 'stops a restored database' do
      deleted(1)
      described_class.export(path, create: true)
      restore_older_database

      expect { verify }.to raise_error(described_class::Error, /names 1 deletion/)
    end

    it 'stops for the list of another installation, and for a database without a number' do
      described_class.export(path, create: true)
      number = DeletedRecord.installation

      DeletedRecord.adopt_installation(1)
      expect { verify }.to raise_error(described_class::Error, /not made by the installation/)

      DeletedRecord.where(record_type: 'installation').delete_all
      expect { verify }.to raise_error(described_class::Error, /not made by the installation/)

      DeletedRecord.adopt_installation(number)
      expect { verify }.not_to raise_error
    end

    it 'stops for an emptied list with a right checksum' do
      deleted(1, deleted_at: 2.days.ago)
      list = travel_to(3.days.ago) { described_class.export(path, create: true) }
      described_class.write(path, list.with(complete_until: described_class.stamp(Time.current), entries: []))

      expect { verify }.to raise_error(described_class::Error, /leaves out 1 deletion/)
    end

    it 'does not stop for a delete that was committed just after the export' do
      list = travel_to(3.days.ago) { described_class.export(path, create: true) }
      described_class.write(path, list.with(complete_until: described_class.stamp(Time.current)))
      deleted(1, deleted_at: 10.minutes.ago)

      expect { verify }.not_to raise_error
    end

    it 'stops while a replay is unfinished' do
      described_class.export(path, create: true)
      DeletedRecord.open_replay

      expect { verify }.to raise_error(described_class::Error, /has not finished/)

      DeletedRecord.close_replay
      expect { verify }.not_to raise_error
    end

    it 'stops when the list is missing or damaged' do
      expect { verify }.to raise_error(described_class::Error, /cannot be read/)

      File.write(path, '')
      expect { verify }.to raise_error(described_class::Error, /damaged/)
    end

    it 'does not ask for a deletion that both sides may have forgotten' do
      deleted(1, deleted_at: 89.days.ago)
      described_class.export(path, create: true)
      restore_older_database

      travel_to(2.days.from_now) { expect { verify }.not_to raise_error }
    end

    it 'runs whenever the app starts' do
      env = { 'RAILS_ENV' => 'test', 'DELETION_LIST_FILE' => path }
      output, status = Open3.capture2e(env, 'bin/rails', 'runner', 'puts 1', chdir: Rails.root.to_s)

      expect(status).not_to be_success
      expect(output).to include('The deletion list cannot be read')
    end
  end

  describe '.apply' do
    let(:number) { DeletedRecord.installation }

    before { described_class.export(path, create: true) }

    def write_list(installation:, entries:)
      described_class.write(path, described_class.read(path).with(installation:, entries:))
    end

    def entry
      described_class::Entry.new(record_type: 'submission', record_id: 2**40,
                                 record_created_at: described_class.stamp(1.year.ago),
                                 deleted_at: described_class.stamp(Time.current))
    end

    it 'refuses the list of another installation, and takes it only when told to' do
      write_list(installation: number + 1, entries: [entry])

      expect { described_class.apply(path) }.to raise_error(described_class::Error, /ACCEPT_LIST=true/)
      expect(DeletedRecord.deletions).to be_empty

      expect { described_class.apply(path, accept_list: true) }.to change(DeletedRecord, :installation).by(1)
      expect { verify }.not_to raise_error
    end

    it 'refuses an empty list, and takes it only when told to' do
      expect { described_class.apply(path) }
        .to raise_error(described_class::Error, /is empty.*complete until \d.*ACCEPT_LIST=true/)
      expect { described_class.apply(path, accept_list: true) }.not_to raise_error
    end

    it "takes the installation's own list" do
      write_list(installation: number, entries: [entry])

      expect { described_class.apply(path) }.not_to raise_error
    end
  end

  describe '.entries_from_log' do
    # What the app writes when a template is deleted.
    let(:own_line) do
      author = create(:user)
      template = create(:template, account: author.account, author:, attachment_count: 0)
      lines = []
      allow(Rails.logger).to receive(:info) { |line| lines << line.to_s }
      template.destroy!
      lines.find { |line| line.include?(described_class::LOG_EVENT) }
    end

    def read_log(*lines)
      File.write(path, lines.map { |line| "#{line}\n" }.join)

      described_class.entries_from_log(path)
    end

    def json_line(message)
      { ts: '2026-01-01T00:00:00.000Z', pid: 1, lvl: 'INFO', tags: described_class::LOG_EVENT, msg: message }.to_json
    end

    it "finds the app's own lines, plain and as JSON" do
      [own_line, "I, [2026-01-01 #1]  INFO -- : [#{described_class::LOG_EVENT}] #{own_line}",
       json_line(own_line)].each do |line|
        entries, skipped = read_log('another line', line)

        expect(entries.map(&:key)).to eq(described_class.recorded_entries.map(&:key))
        expect(skipped).to eq(0)
      end
    end

    it 'skips and counts lines in which a request only sent the name of the event' do
      sent = [described_class::LOG_EVENT, own_line, described_class::LOG_START]
      requests = sent.map { |id| { method: 'GET', path: '/sign_in', params: { id: } }.to_json }
      lines = requests + requests.map { |line| json_line(line) } +
              ["GET /sign_in?id=#{described_class::LOG_EVENT}", "{ #{described_class::LOG_EVENT}"]

      entries, skipped = read_log(*lines, own_line)

      expect(entries.map(&:record_type)).to eq(['template'])
      expect(skipped).to eq(lines.size)
    end

    it 'stops for a deletion that is cut or not complete, instead of leaving it out' do
      cut = own_line[0, own_line.size - 20]
      incomplete = JSON.parse(own_line).except('deleted_at').to_json

      [cut, json_line(own_line)[0...-20], incomplete, json_line(incomplete)].each do |line|
        expect { read_log(line) }.to raise_error(described_class::Error)
      end
    end
  end
end
