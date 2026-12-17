# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'json'
require 'jwt'

# Fetches and caches a JSON Web Key Set.
#
#   * The URL is passed in (the verifier uses SERVICE_JWT_JWKS_URL).
#   * A successful fetch is cached in `Rails.cache` for five minutes.
#   * A `kid` that is not in the cached set forces one refetch before it is
#     reported absent, which handles a key rotation at the issuer.
#   * Anonymous callers can present any token, so fetches are bounded per process and
#     URL: no two fetches closer than MIN_FETCH_INTERVAL (unknown-kid refetches), and
#     after a failed fetch no new attempt is made inside that interval (it fails
#     closed with {JwksUnreachable}). Only one fetch runs at a time per process and URL:
#     requests that need a fetch while one is running fail closed instead of starting
#     their own. A flood of forged tokens costs at most one fetch.
#     Consequence: a newly rotated key may be rejected for up to MIN_FETCH_INTERVAL seconds
#     after the last fetch, so publish new keys at least that long before signing with them.
#   * Network failures and non-2xx responses raise {JwksUnreachable}; an invalid
#     document raises {JwksMalformed}.
module ServiceAuth
  class JwksClient
    class JwksError < StandardError; end
    class JwksUnreachable < JwksError; end
    class JwksMalformed < JwksError; end

    CACHE_KEY_PREFIX = 'service_auth_jwks'
    CACHE_TTL = 5.minutes
    REQUEST_TIMEOUT = 5
    MIN_FETCH_INTERVAL = 30 # seconds, per process and URL

    FETCH_LOCK = Mutex.new

    # When fetches happened, per URL: { at:, failed:, inflight: }. Guarded by FETCH_LOCK.
    def self.fetch_state
      @fetch_state ||= {}
    end

    # Forget when fetches happened (tests).
    def self.reset_fetch_floor!
      FETCH_LOCK.synchronize { fetch_state.clear }
    end

    def initialize(jwks_url: nil, cache: Rails.cache, http: nil, min_fetch_interval: MIN_FETCH_INTERVAL)
      @jwks_url = jwks_url
      @cache = cache
      @http = http
      @min_fetch_interval = min_fetch_interval
    end

    attr_reader :jwks_url

    # Find the public-key JWK for the given `kid`. Forces one refetch
    # on a cache miss before reporting absent.
    #
    # @param kid [String] the kid header value from the SignedJWT
    # @return [Hash, nil] the JWK (Ruby hash form) for `kid`, or nil
    def find_key(kid)
      return nil if kid.nil? || kid.empty?

      jwks = current_jwks
      match = locate(jwks, kid)
      return match if match

      # An unknown kid forces a refetch (a key rotation), but a flood of made-up
      # kids must not turn into a flood of requests to the issuer.
      return nil unless refetch_allowed?

      # The claim is released whatever happens next, including a failure to log.
      begin
        Rails.logger.info(ServiceAuth::LogSafe.line(event: 'jwks_cache_miss', kid:, action: 'forcing refetch'))
        jwks = force_refetch!
        locate(jwks, kid)
      ensure
        release_claim!
      end
    end

    # Drop the cache entry. Public for tests + operator hot-reload.
    def reset_cache!
      @cache.delete(cache_key)
    end

    # Force a fresh HTTP fetch + cache write.
    #
    # @raise [ServiceAuth::JwksClient::JwksUnreachable] on 5xx / network
    # @raise [ServiceAuth::JwksClient::JwksMalformed] on JSON / JWKS parse
    def force_refetch!
      failed = true
      raw = fetch_jwks_json
      jwks = parse_jwks(raw)
      @cache.write(cache_key, jwks, expires_in: CACHE_TTL)
      Rails.logger.info(ServiceAuth::LogSafe.line(event: 'jwks_fetched', url: @jwks_url, keys: jwks['keys']&.size || 0))
      failed = false
      jwks
    ensure
      # Any error, of any kind, counts as a failed fetch and starts the floor.
      finish_fetch(failed)
    end

    private

    # An unknown kid may refetch only when no fetch is running and none happened within the interval.
    def refetch_allowed?
      claim_fetch? { |state, now| state.nil? || (!state[:inflight] && now - state[:at] >= @min_fetch_interval) }
    end

    def current_jwks
      cached = @cache.read(cache_key)
      return cached if cached

      # Cold cache: fetch, unless one is already running or one failed within the interval
      # (fail closed, so requests never pile up on a slow or dead issuer).
      allowed = claim_fetch? do |state, now|
        state.nil? || !(state[:inflight] || (state[:failed] && now - state[:at] < @min_fetch_interval))
      end
      raise JwksUnreachable, 'jwks-fetch-floor' unless allowed

      begin
        force_refetch!
      ensure
        release_claim!
      end
    end

    # Records how a fetch ended and clears this thread's in-flight mark.
    def finish_fetch(failed)
      FETCH_LOCK.synchronize do
        state = self.class.fetch_state[@jwks_url]
        mine = state.nil? || state[:owner].nil? || state[:owner] == Thread.current

        self.class.fetch_state[@jwks_url] =
          mine ? { at: monotonic_now, failed:, inflight: false } : state
      end
    end

    # Clears this thread's in-flight mark, so a failure anywhere after a claim (a log
    # line, a parse error, anything) can never leave the process refusing every request.
    def release_claim!
      FETCH_LOCK.synchronize do
        state = self.class.fetch_state[@jwks_url]
        state[:inflight] = false if state && state[:owner] == Thread.current
      end
    end

    # Checks the rule and, when it allows a fetch, records it, atomically.
    def claim_fetch?
      FETCH_LOCK.synchronize do
        now = monotonic_now
        allowed = yield(self.class.fetch_state[@jwks_url], now)
        self.class.fetch_state[@jwks_url] = { at: now, failed: false, inflight: true, owner: Thread.current } if allowed
        allowed
      end
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def cache_key
      "#{CACHE_KEY_PREFIX}:#{@jwks_url}"
    end

    # Hits the configured JWKS URL and returns the response body.
    def fetch_jwks_json
      uri = URI.parse(@jwks_url)
      raise JwksUnreachable, "jwks-bad-url: #{@jwks_url}" unless %w[http https].include?(uri.scheme)

      http = @http || build_http(uri)
      request = Net::HTTP::Get.new(uri.request_uri, 'Accept' => 'application/json')

      response = http.request(request)
      raise JwksUnreachable, "jwks-http-#{response.code}" unless response.is_a?(Net::HTTPSuccess)

      response.body
    rescue SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError,
           URI::InvalidURIError => e
      raise JwksUnreachable, "jwks-io: #{e.message}"
    end

    def build_http(uri)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = REQUEST_TIMEOUT
      http.read_timeout = REQUEST_TIMEOUT
      http
    end

    def parse_jwks(raw)
      parsed = JSON.parse(raw)
      raise JwksMalformed, 'jwks-no-keys-array' unless parsed.is_a?(Hash) && parsed['keys'].is_a?(Array)

      parsed
    rescue JSON::ParserError => e
      raise JwksMalformed, "jwks-json: #{e.message}"
    end

    def locate(jwks, kid)
      jwks['keys'].find { |k| k['kid'] == kid }
    end
  end
end
