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
      expect(File.read(path).lines.first).to match(/\Adeletion-list 1\tcovers-from\t\S+Z\n\z/)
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
      DeletedRecord.delete_all
      before = File.binread(path)

      expect { described_class.export(path) }.to raise_error(described_class::Error, /Apply the list first/)
      expect(File.binread(path)).to eq(before)
    end

    it 'creates a missing list only on request' do
      expect { described_class.export(path) }.to raise_error(described_class::Error, /cannot be read/)
      expect(File).not_to exist(path)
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
      DeletedRecord.delete_all

      expect { verify }.to raise_error(described_class::Error, /names 1 deletion/)
    end

    it 'stops when the list is missing or damaged' do
      expect { verify }.to raise_error(described_class::Error, /cannot be read/)

      File.write(path, '')
      expect { verify }.to raise_error(described_class::Error, /damaged/)
    end

    it 'does not ask for a deletion that both sides may have forgotten' do
      deleted(1, deleted_at: 89.days.ago)
      described_class.export(path, create: true)
      DeletedRecord.delete_all

      travel_to(2.days.from_now) { expect { verify }.not_to raise_error }
    end

    it 'runs whenever the app starts' do
      env = { 'RAILS_ENV' => 'test', 'DELETION_LIST_FILE' => path }
      output, status = Open3.capture2e(env, 'bin/rails', 'runner', 'puts 1', chdir: Rails.root.to_s)

      expect(status).not_to be_success
      expect(output).to include('The deletion list cannot be read')
    end
  end

  describe '.entries_from_log' do
    it "finds the app's own lines among others" do
      lines = []
      allow(Rails.logger).to receive(:info) { |line| lines << line }
      template = create(:template, attachment_count: 0)
      template.destroy!
      File.write(path, ['other line', *lines.map { |line| "2026-01-01 app | #{line}" }].join("\n"))

      entries = described_class.entries_from_log(path)

      expect(entries.map(&:key)).to eq(described_class.recorded_entries.map(&:key))
      expect(entries.map(&:record_type)).to eq(['template'])
    end

    it 'refuses a line it cannot read instead of leaving it out' do
      File.write(path, %({"event":"#{described_class::LOG_EVENT}","record_type":"template"}\n))
      expect { described_class.entries_from_log(path) }.to raise_error(described_class::Error)

      File.write(path, %({"event":"#{described_class::LOG_EVENT}","record_ty\n))
      expect { described_class.entries_from_log(path) }.to raise_error(described_class::Error)
    end
  end
end
