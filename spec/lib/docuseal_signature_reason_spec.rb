# frozen_string_literal: true

require 'rails_helper'

# SIGNATURE_REASON: the reason text inside PDF signatures.
RSpec.describe Docuseal, '.signature_reason' do
  def reasons
    [Submissions::GenerateResultAttachments.sign_reason('a@example.test'),
     Submissions::GenerateAuditTrail.sign_reason]
  end

  it 'is the default when unset or empty' do
    [nil, '  '].each do |value|
      with_env('SIGNATURE_REASON' => value) { expect(reasons).to all(eq('Signed with DocuSeal.com')) }
    end
  end

  it "is the operator's text as written, within the limit" do
    with_env('SIGNATURE_REASON' => "Signed 100% with\ncare") do
      expect(reasons).to all(eq('Signed 100% with care'))
    end

    with_env('SIGNATURE_REASON' => 'a' * 500) { expect(reasons.first.length).to eq(200) }
  end
end
