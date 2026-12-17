# frozen_string_literal: true

require 'rails_helper'

# A token with a made-up kid forces a refetch of the key set (a key rotation looks the
# same), and anyone can present such a token. A flood of them, or a cold cache with the
# issuer down, must not become a flood of requests to the issuer.
describe ServiceAuth::JwksClient do
  let(:url) { 'https://idp.example.test/jwks' }
  let(:client) { described_class.new(jwks_url: url, cache: ActiveSupport::Cache::MemoryStore.new) }
  let(:clock) { { now: 1000.0 } }
  let(:json) { { 'Content-Type' => 'application/json' } }

  before do
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock[:now] }
  end

  context 'with the issuer up' do
    before do
      stub_request(:get, url).to_return(status: 200, headers: json, body: { keys: [{ kid: 'known', kty: 'EC' }] }.to_json)
    end

    it 'makes at most one fetch for a flood of tokens with random kids' do
      30.times { expect(client.find_key("made-up-#{SecureRandom.hex(4)}")).to be_nil }

      expect(a_request(:get, url)).to have_been_made.once
    end

    it 'still serves a known kid from the cache' do
      10.times { client.find_key("made-up-#{SecureRandom.hex(4)}") }

      expect(client.find_key('known')).to include('kid' => 'known')
    end

    it 'allows one more fetch once the interval has passed' do
      client.find_key('made-up-1')
      clock[:now] += described_class::MIN_FETCH_INTERVAL + 1

      10.times { client.find_key("made-up-#{SecureRandom.hex(4)}") }

      expect(a_request(:get, url)).to have_been_made.twice
    end

    it 'picks up a rotated key after the interval' do
      client.find_key('known')
      stub_request(:get, url).to_return(status: 200, headers: json, body: { keys: [{ kid: 'rotated', kty: 'EC' }] }.to_json)
      clock[:now] += described_class::MIN_FETCH_INTERVAL + 1

      expect(client.find_key('rotated')).to include('kid' => 'rotated')
    end
  end

  context 'with the issuer down and a cold cache' do
    before { stub_request(:get, url).to_return(status: 503) }

    it 'makes one attempt and then fails closed without fetching, for the whole interval' do
      20.times { expect { client.find_key("made-up-#{SecureRandom.hex(4)}") }.to raise_error(described_class::JwksUnreachable) }

      expect(a_request(:get, url)).to have_been_made.once
    end

    it 'tries again after the interval' do
      expect { client.find_key('a') }.to raise_error(described_class::JwksUnreachable)
      clock[:now] += described_class::MIN_FETCH_INTERVAL + 1
      expect { client.find_key('b') }.to raise_error(described_class::JwksUnreachable)

      expect(a_request(:get, url)).to have_been_made.twice
    end
  end

  context 'with failures of any kind' do
    {
      'a timeout' => ->(stub) { stub.to_timeout },
      'a refused connection' => ->(stub) { stub.to_raise(Errno::ECONNREFUSED) },
      'an unreachable host' => ->(stub) { stub.to_raise(Errno::EHOSTUNREACH) },
      'a reset connection' => ->(stub) { stub.to_raise(Errno::ECONNRESET) },
      'an invalid body' => ->(stub) { stub.to_return(status: 200, body: 'not json') }
    }.each do |name, failure|
      it "counts #{name} as a failed fetch and starts the floor" do
        failure.call(stub_request(:get, url))

        5.times { expect { client.find_key("made-up-#{SecureRandom.hex(4)}") }.to raise_error(described_class::JwksError) }

        expect(a_request(:get, url)).to have_been_made.once
      end
    end
  end

  describe 'single flight' do
    # A fake HTTP client whose request blocks until it is released, so the first fetch
    # is certainly still running when the others arrive (no sleeps, no timing).
    let(:started) { Queue.new }
    let(:release) { Queue.new }
    let(:calls) { Queue.new }
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:http) do
      response = Net::HTTPOK.new('1.1', '200', 'OK')
      response.define_singleton_method(:body) { { keys: [{ kid: 'known', kty: 'EC' }] }.to_json }
      started_queue = started
      release_queue = release
      calls_queue = calls

      Object.new.tap do |fake|
        fake.define_singleton_method(:request) do |_request|
          calls_queue << true
          started_queue << true
          release_queue.pop(timeout: 5)
          response
        end
      end
    end

    it 'makes exactly one network call while concurrent requests need the key set' do
      first = Thread.new { described_class.new(jwks_url: url, cache:, http:).find_key('known') }
      started.pop # the first fetch is now in flight and holding

      others = Array.new(10) do
        Thread.new do
          described_class.new(jwks_url: url, cache:, http:).find_key('known')
        rescue described_class::JwksUnreachable
          :refused
        end
      end
      results = others.map(&:value)
      release << true

      expect(first.value).to include('kid' => 'known')
      expect(results).to all(eq(:refused))
      expect(calls.size).to eq(1)
    end
  end

  describe 'releasing the in-flight mark' do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:inflight) { described_class.fetch_state[url]&.fetch(:inflight, false) }

    before do
      stub_request(:get, url).to_return(status: 200, headers: json, body: { keys: [{ kid: 'known', kty: 'EC' }] }.to_json)
      described_class.new(jwks_url: url, cache:).find_key('known') # warm cache, first fetch
      clock[:now] += described_class::MIN_FETCH_INTERVAL + 1
    end

    it 'is released when the logger itself raises, and a known key still works' do
      allow(Rails.logger).to receive(:info).and_raise(RuntimeError, 'logger down')

      expect { described_class.new(jwks_url: url, cache:).find_key('unknown') }.to raise_error(RuntimeError)
      expect(inflight).to be(false)

      allow(Rails.logger).to receive(:info).and_call_original
      expect(described_class.new(jwks_url: url, cache:).find_key('known')).to include('kid' => 'known')
    end

    it 'is released when the fetch raises something unexpected' do
      http = Object.new
      http.define_singleton_method(:request) { |_request| raise 'boom' }

      expect { described_class.new(jwks_url: url, cache:, http:).find_key('unknown') }.to raise_error(RuntimeError, 'boom')
      expect(inflight).to be(false)
    end

    it 'survives a key id that is not valid UTF-8 and leaves nothing marked' do
      expect(described_class.new(jwks_url: url, cache:).find_key(+"bad\xFF")).to be_nil
      expect(inflight).to be(false)

      expect(described_class.new(jwks_url: url, cache:).find_key('known')).to include('kid' => 'known')
    end
  end
end
