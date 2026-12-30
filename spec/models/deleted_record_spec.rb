# frozen_string_literal: true

require 'rails_helper'

# A permanent deletion leaves a record (ids and times only), in the transaction that deletes.
RSpec.describe DeletedRecord do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user, attachment_count: 0) }

  def create_submission
    create(:submission, :with_submitters, template:, created_by_user: user)
  end

  def recorded
    described_class.order(:id).pluck(:record_type, :record_id, :record_created_at)
  end

  def key(record)
    [record.model_name.singular, record.id, record.reload.created_at]
  end

  it 'holds ids and times only' do
    expect(described_class.column_names).to match_array(%w[id record_type record_id record_created_at deleted_at])
  end

  it 'records a deleted document with its creation time' do
    submission = create_submission
    expected = key(submission)

    submission.destroy!

    expect(recorded).to eq([expected])
    expect(described_class.sole.deleted_at).to be_within(1.minute).of(Time.current)
  end

  it 'records a template and every document that goes with it' do
    documents = [create_submission, create_submission].map { |submission| key(submission) }
    expected = key(template)

    template.reload.destroy!

    expect(recorded).to match_array(documents + [expected])
    expect(recorded.last).to eq(expected)
  end

  it 'records an account with its users, templates and documents, children first' do
    create_submission
    account.reload.destroy!

    expect(recorded.map(&:first)).to eq(%w[submission template user account])
  end

  it 'leaves nothing when the transaction around the delete is cancelled' do
    submission = create_submission
    allow(Rails.logger).to receive(:info)

    Submission.transaction(requires_new: true) do
      submission.destroy!
      expect(described_class.count).to eq(1)

      raise ActiveRecord::Rollback
    end

    expect(described_class.count).to eq(0)
    expect(Submission).to exist(submission.id)
    expect(Rails.logger).not_to have_received(:info).with(a_string_including(DeletionList::LOG_EVENT))
  end

  it 'does not delete when the record cannot be written' do
    submission = create_submission
    allow(described_class).to receive(:insert).and_raise(ActiveRecord::StatementInvalid, 'no')

    expect { submission.destroy! }.to raise_error(ActiveRecord::StatementInvalid)
    expect(Submission).to exist(submission.id)
  end

  it 'refuses delete, which would leave no record' do
    [create_submission, template, user, account].each do |record|
      expect { record.delete }.to raise_error(DeletionList::Error)
      expect(record.class).to exist(record.id)
    end
  end

  it 'keeps one record when the same row is deleted twice at the same time' do
    submission = create_submission
    same = Submission.find(submission.id)

    submission.destroy!

    expect { same.destroy }.not_to raise_error
    expect(described_class.count).to eq(1)
  end

  it 'records neither an archived document nor a rebuilt preview' do
    submission = create_submission
    submission.update!(archived_at: Time.current)
    submission.preview_documents.attach(io: StringIO.new('x'), filename: 'x.txt')
    submission.preview_documents.each(&:destroy)

    expect(described_class.count).to eq(0)
  end

  it 'writes one log line without a name' do
    submission = create_submission
    submission.update!(name: 'Secret title')
    lines = []
    allow(Rails.logger).to receive(:info) { |line| lines << line }

    submission.destroy!

    line = lines.grep(/#{DeletionList::LOG_EVENT}/o).sole
    expect(JSON.parse(line).keys).to eq(%w[event record_type record_id record_created_at deleted_at])
    expect(line).to include(%("record_id":#{submission.id}))
  end

  it 'forgets records when no backup can be that old, 90 days unless set' do
    ages = [89, 91].map { |days| days.days.ago }
    rows = ages.each_with_index.map do |deleted_at, index|
      { record_type: 'submission', record_id: index + 1, record_created_at: 1.year.ago, deleted_at: }
    end
    described_class.insert_all!(rows)
    described_class.instance_variable_set(:@expired_removed_at, nil)

    described_class.add(record_type: 'submission', record_id: 3, record_created_at: 1.year.ago)

    expect(described_class.order(:record_id).pluck(:record_id)).to eq([1, 3])
  end

  it 'takes the days from DELETION_RECORD_DAYS and ignores a value that is no number of days' do
    { '60' => 60, '0' => 90, 'many' => 90, nil => 90 }.each do |value, days|
      with_env('DELETION_RECORD_DAYS' => value) do
        expect(described_class.keep_from).to be_within(1.hour).of(days.days.ago)
      end
    end
  end
end
