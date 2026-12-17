# frozen_string_literal: true

require 'rails_helper'

describe ServiceAuth::LogSafe do
  it 'makes invalid UTF-8 encodable instead of raising' do
    line = described_class.line(event: 'x', service_subject: +"svc\xFF", kid: "k\xFE".b)

    parsed = JSON.parse(line)
    expect(parsed['service_subject']).to eq('svc?')
    expect(parsed['kid']).to eq('k?')
  end

  it 'caps the length of a value' do
    expect(described_class.value('a' * 1000).length).to eq(described_class::MAX_LENGTH)
  end

  it 'escapes line breaks so the line is a single line' do
    line = described_class.line(event: 'x', kid: %(a\r\n{"event":"forged"}))

    expect(line).not_to match(/[\r\n]/)
    expect(JSON.parse(line)['event']).to eq('x')
  end

  it 'keeps numbers as numbers and never raises' do
    expect(JSON.parse(described_class.line(event: 'x', user_id: 7))['user_id']).to eq(7)
    expect { described_class.line(event: Object.new) }.not_to raise_error
  end
end
