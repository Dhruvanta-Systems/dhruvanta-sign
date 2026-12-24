# frozen_string_literal: true

module DownloadUtils
  LOCALHOSTS = Set[
    '0.0.0.0',
    '127.0.0.1',
    '127.0.1.1',
    'localhost',
    'localhost.localdomain',
    '::1',
    '[::1]',
    'ip6-localhost',
    'ip6-loopback',
    '127.0.0.0',
    '127.255.255.255',
    '::',
    '0:0:0:0:0:0:0:1',
    '[0:0:0:0:0:0:0:1]',
    '0000:0000:0000:0000:0000:0000:0000:0001',
    '[0000:0000:0000:0000:0000:0000:0000:0001]',
    '::0',
    '0::0',
    '::ffff:127.0.0.1',
    '[::ffff:127.0.0.1]',
    '::ffff:7f00:1',
    '[::ffff:7f00:1]',
    'local',
    'localhost.local',
    'ip6-localnet',
    'ip6-allnodes',
    'ip6-allrouters'
  ].freeze

  UnableToDownload = Class.new(StandardError)

  DEFAULT_MAX_SIZE = 100.megabytes
  DEFAULT_DEADLINE = 60
  DEFAULT_OPEN_TIMEOUT = 10
  DEFAULT_READ_TIMEOUT = 20
  MAX_REDIRECTS = 3
  MAX_HEADER_BYTES = 64.kilobytes
  MAX_HEADER_TOTAL_BYTES = 1.megabyte
  REDIRECT_STATUSES = [301, 302, 303, 307, 308].freeze

  # Addresses a download may never connect to: loopback, private, shared (CGNAT),
  # link-local (incl. cloud metadata 169.254.169.254), unspecified, documentation,
  # benchmarking, multicast and reserved ranges.
  BLOCKED_IPV4 = %w[
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
    192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15
    198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
  ].map { |cidr| IPAddr.new(cidr) }.freeze

  # IPv6 is allow-listed: only global unicast (2000::/3) minus the ranges below.
  # That excludes ::, ::1, fc00::/7, fe80::/10, fec0::/10 and ff00::/8.
  # IPv4-mapped and IPv4-compatible addresses are unwrapped and checked as IPv4.
  GLOBAL_UNICAST_IPV6 = IPAddr.new('2000::/3')
  BLOCKED_IPV6 = %w[2001::/32 2001:db8::/32 2002::/16].map { |cidr| IPAddr.new(cidr) }.freeze

  # Extended onto the connection's buffered socket: Net::HTTP reads header lines with no
  # length or count limit. Two caps: one header line (the read buffer only outgrows one read
  # while no line end has arrived), and the total of all lines read on the connection
  # (status line, headers, chunk sizes and trailers; body bytes are not read by line).
  module HeaderLimit
    def readuntil(terminator, ignore_eof = false)
      line = super

      @header_bytes = @header_bytes.to_i + line.bytesize

      raise Net::HTTPBadResponse, 'response headers too large' if @header_bytes > DownloadUtils::MAX_HEADER_TOTAL_BYTES

      line
    end

    private

    def rbuf_fill
      super

      raise Net::HTTPBadResponse, 'response header too large' if @rbuf.bytesize > DownloadUtils::MAX_HEADER_BYTES
    end
  end

  module_function

  # Limits are read on every call so an installation can tune them with the environment.
  def max_size
    ENV.fetch('DOWNLOAD_MAX_BYTES', DEFAULT_MAX_SIZE).to_i
  end

  def deadline_seconds
    ENV.fetch('DOWNLOAD_DEADLINE_SECONDS', DEFAULT_DEADLINE).to_f
  end

  def open_timeout_seconds
    ENV.fetch('DOWNLOAD_OPEN_TIMEOUT_SECONDS', DEFAULT_OPEN_TIMEOUT).to_f
  end

  def read_timeout_seconds
    ENV.fetch('DOWNLOAD_READ_TIMEOUT_SECONDS', DEFAULT_READ_TIMEOUT).to_f
  end

  def call(url, validate: Docuseal.multitenant?)
    uri = parse_uri(url)
    deadline = monotonic_now + deadline_seconds
    redirects = 0

    loop do
      # Every hop is vetted again, and the vetted address is the one connected to.
      address = validate_uri!(uri) if validate

      resp, body = fetch(uri, address:, deadline:)

      location = resp.headers['location'].presence if REDIRECT_STATUSES.include?(resp.status)

      if location
        raise UnableToDownload, "Error loading: #{uri}. Too many redirects." if (redirects += 1) > MAX_REDIRECTS

        uri = parse_uri(URI.join(uri.to_s, location).to_s)

        next
      end

      raise UnableToDownload, "Error loading: #{uri}" if resp.status >= 400

      resp.env.body = body

      return resp
    end
  rescue Faraday::Error, SocketError, SystemCallError, OpenSSL::SSL::SSLError, Timeout::Error, URI::Error,
         Addressable::URI::InvalidURIError, IPAddr::Error, Zlib::Error => e
    raise UnableToDownload, "Error loading: #{url}. #{e.class.name.split('::').last}"
  end

  # Vets a URL without fetching it. Use before anything that could answer for the URL
  # without a download (a cache hit), so a cached URL is vetted like a new one.
  def validate_url!(url)
    validate_uri!(parse_uri(url))
  rescue URI::Error, Addressable::URI::InvalidURIError, SocketError, SystemCallError, Timeout::Error,
         IPAddr::Error => e
    raise UnableToDownload, "Error loading: #{url}. #{e.class.name.split('::').last}"
  end

  def parse_uri(url)
    URI(url.to_s)
  rescue URI::Error
    URI(Addressable::URI.parse(url.to_s).normalize.to_s)
  end

  # Returns the vetted address to connect to.
  def validate_uri!(uri)
    raise UnableToDownload, "Error loading: #{uri}. Only HTTPS is allowed." if uri.scheme != 'https' ||
                                                                               [443, nil].exclude?(uri.port)
    raise UnableToDownload, "Error loading: #{uri}. Can't download from localhost." if uri.host.in?(LOCALHOSTS)

    resolve_public_address!(uri.host, uri:)
  end

  # Resolves the host once. Every resolved address must be public, otherwise the
  # request is refused. The returned address is what the caller must connect to.
  def resolve_public_address!(host, uri: host)
    host = host.to_s.delete_prefix('[').delete_suffix(']').delete_suffix('.')
    addresses = begin
      literal_addresses(host) || resolve(host)
    rescue SocketError, Timeout::Error
      [] # a name that does not exist raises; answer exactly like a non-public one
    end

    # One message for "does not resolve" and "resolves to a non-public address", so a
    # caller cannot use the error text to learn which internal names exist.
    if addresses.empty? || !addresses.all? { |address| public_address?(address) }
      raise UnableToDownload, "Error loading: #{uri}. Can't download from this address."
    end

    addresses.find { |address| address.exclude?(':') } || addresses.first
  end

  # An IP literal is vetted as written and never sent to the resolver. Forms the strict
  # parser rejects (decimal, octal or hex IPv4) still go to the resolver, which returns
  # the numeric address that is vetted and connected to.
  def literal_addresses(host)
    [IPAddr.new(host.split('%', 2).first).to_s]
  rescue IPAddr::Error
    nil
  end

  def resolve(host)
    Timeout.timeout(open_timeout_seconds) do
      Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map { |info| info.ip_address.to_s.split('%', 2).first }.uniq
    end
  end

  def public_address?(value)
    ip = IPAddr.new(value.to_s).native

    if ip.ipv4?
      BLOCKED_IPV4.none? { |range| range.include?(ip) }
    else
      GLOBAL_UNICAST_IPV6.include?(ip) && BLOCKED_IPV6.none? { |range| range.include?(ip) }
    end
  rescue IPAddr::Error
    false
  end

  def fetch(uri, address:, deadline:)
    remaining = deadline - monotonic_now

    raise UnableToDownload, "Error loading: #{uri}. Timed out." if remaining <= 0

    body = ''.b

    # The deadline covers the whole hop (connect, TLS, status line, headers and body), not
    # just the body: Net::HTTP only starts streaming once the headers are in.
    resp = Timeout.timeout(remaining) do
      conn(address:).get(uri) do |req|
        req.options.open_timeout = [open_timeout_seconds, remaining].min
        req.options.read_timeout = [read_timeout_seconds, remaining].min

        req.options.on_data = proc do |chunk, received_bytes, env|
          if env.response_headers['content-length'].to_i > max_size || received_bytes > max_size
            raise UnableToDownload, "Error loading: #{uri}. File is too large."
          end

          raise UnableToDownload, "Error loading: #{uri}. Timed out." if monotonic_now > deadline

          body << chunk if env.status < 300
        end
      end
    end

    [resp, body]
  rescue Timeout::Error, Faraday::TimeoutError
    raise UnableToDownload, "Error loading: #{uri}. Timed out."
  end

  # With an address, the socket connects to that address while the URL keeps the
  # hostname, so SNI, certificate verification and the Host header stay on the name.
  def conn(address: nil)
    Faraday.new do |faraday|
      faraday.adapter :net_http do |http|
        http.ipaddr = address if address
        http.define_singleton_method(:connect) do
          super()
          @socket.extend(HeaderLimit)
        end
      end
    end
  end

  def monotonic_now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
