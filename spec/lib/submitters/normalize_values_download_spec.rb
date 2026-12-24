# frozen_string_literal: true

require 'rails_helper'

describe Submitters::NormalizeValues do
  describe '.find_or_create_blob_from_url' do
    let(:account) { Struct.new(:id).new(1) }
    let(:url) { 'https://moved.example.test/doc.pdf' }

    it 'vets the host before a cached URL can answer, so a host that now resolves privately is refused' do
      described_class::CHECKSUM_CACHE_STORE.write("1:#{url}", 'cached-checksum')
      cached_blob = Object.new
      allow(described_class).to receive(:find_blob_by_checksum).and_return(cached_blob)
      allow(DownloadUtils).to receive(:resolve).and_return(['10.0.0.5'])

      expect { described_class.find_or_create_blob_from_url(account, url) }
        .to raise_error(DownloadUtils::UnableToDownload, /Can't download from this address/)
    ensure
      described_class::CHECKSUM_CACHE_STORE.delete("1:#{url}")
    end

    it 'still serves a cached URL whose host is public' do
      described_class::CHECKSUM_CACHE_STORE.write("1:#{url}", 'cached-checksum')
      cached_blob = Object.new
      allow(described_class).to receive(:find_blob_by_checksum).and_return(cached_blob)
      allow(DownloadUtils).to receive(:resolve).and_return(['93.184.216.34'])

      expect(described_class.find_or_create_blob_from_url(account, url)).to equal(cached_blob)
    ensure
      described_class::CHECKSUM_CACHE_STORE.delete("1:#{url}")
    end
  end
end
