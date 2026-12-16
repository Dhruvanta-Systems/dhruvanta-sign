# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'download_blob utility' do
  it 'defers revokeObjectURL and checks response status and %PDF- signature' do
    source = Rails.root.join('app/javascript/utils/download_blob.js').read

    expect(source).to include('if (!resp.ok)')
    expect(source).to include("header !== '%PDF-'")
    expect(source).to include('setTimeout(() => URL.revokeObjectURL(blobUrl), REVOKE_DELAY_MS)')
  end
end
