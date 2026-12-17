# frozen_string_literal: true

require 'rails_helper'
require_relative '../support/safe_return_path_corpus'

describe SafeReturnPath do
  SafeReturnPathCorpus::REFUSED.each do |value|
    it "refuses #{value.inspect}" do
      expect(described_class.call(value)).to be_nil
    end
  end

  SafeReturnPathCorpus::ACCEPTED.each do |value, expected|
    it "accepts #{value.inspect} as #{expected.inspect}" do
      expect(described_class.call(value)).to eq(expected)
    end
  end
end
