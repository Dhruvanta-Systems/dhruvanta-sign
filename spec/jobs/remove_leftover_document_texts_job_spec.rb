# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoveLeftoverDocumentTextsJob do
  let(:account) { create(:account) }
  let(:lines) { [] }

  before do
    use_test_redis!.call('DEL', described_class::CLAIM_KEY, described_class::DONE_KEY)
    DocumentMetadata.create!(account:, blob_checksum: 'gone', text_runs: { '0' => [{ text: 'Secret words' }] })
    allow(Rails.logger).to receive(:info) { |line| lines << line.to_s }
  end

  def logged
    lines.grep(/leftover_document_texts/)
  end

  # What Redis does by itself when the hour or the day is over.
  def forget(key)
    Sidekiq.redis { |connection| connection.call('DEL', key) }
  end

  it 'removes leftovers and logs numbers only' do
    described_class.new.perform

    expect(DocumentMetadata.count).to eq(0)
    expect(logged).to eq(['{"event":"leftover_document_texts","checked":1,"removed":1,"left":0}'])
  end

  it 'also logs when there was nothing to do' do
    DocumentMetadata.delete_all

    described_class.new.perform

    expect(logged).to eq(['{"event":"leftover_document_texts","checked":0,"removed":0,"left":0}'])
  end

  it 'runs once when several processes ask after a start' do
    3.times { described_class.new.perform(described_class::AFTER_START) }

    expect(logged.size).to eq(1)
  end

  it 'runs once a day, and again after a new start' do
    described_class.new.perform
    forget(described_class::CLAIM_KEY)

    described_class.new.perform
    expect(logged.size).to eq(1)

    described_class.new.perform(described_class::AFTER_START)
    expect(logged.size).to eq(2)

    [described_class::CLAIM_KEY, described_class::DONE_KEY].each { |key| forget(key) }
    described_class.new.perform
    expect(logged.size).to eq(3)
  end

  it 'gives the claim back when it fails, so that the retry runs' do
    allow(DocumentMetadatas::RemoveLeftovers).to receive(:call).and_raise(ActiveRecord::StatementInvalid, 'no')
    expect { described_class.new.perform }.to raise_error(ActiveRecord::StatementInvalid)

    allow(DocumentMetadatas::RemoveLeftovers).to receive(:call).and_call_original
    described_class.new.perform

    expect(logged.size).to eq(1)
  end

  it 'lets its claims run out' do
    described_class.new.perform

    ttl = [described_class::CLAIM_KEY, described_class::DONE_KEY].map do |key|
      Sidekiq.redis { |connection| connection.call('TTL', key) }
    end

    expect(ttl).to match([be_between(1, 1.hour.to_i), be_between(1.hour.to_i, 23.hours.to_i)])
  end

  # The scheduler does not run in tests, so its source is checked.
  it 'is enqueued after each start and every hour' do
    source = Rails.root.join('config/initializers/reminder_scheduler.rb').read

    expect(source).to match(/sleep 2\.minutes\.to_i\s+#{described_class}\.perform_async\(\S+::AFTER_START\)/)
    expect(source.split('loop do').last).to match(/^\s+#{described_class}\.perform_async\b/)
  end
end
