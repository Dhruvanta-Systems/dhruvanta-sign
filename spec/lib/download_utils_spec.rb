# frozen_string_literal: true

require 'rails_helper'

describe DownloadUtils do
  let(:public_ip) { '93.184.216.34' }
  let(:url) { 'https://files.example.test/doc.pdf' }

  def stub_dns(mapping)
    allow(described_class).to receive(:resolve) { |host| mapping.fetch(host) }
  end

  describe '.public_address?' do
    # Guards: BLOCKED_IPV4 entries in lib/download_utils.rb
    {
      '0.0.0.0' => '0/8', '0.1.2.3' => '0/8', '10.0.0.1' => '10/8', '10.255.255.255' => '10/8',
      '100.64.0.1' => 'CGNAT', '100.127.255.254' => 'CGNAT', '127.0.0.1' => 'loopback', '127.9.9.9' => 'loopback',
      '169.254.169.254' => 'link-local metadata', '172.16.0.1' => '172.16/12', '172.31.255.255' => '172.16/12',
      '192.168.1.1' => '192.168/16', '192.0.0.8' => '192.0.0/24', '192.0.2.1' => 'TEST-NET-1',
      '198.18.0.1' => 'benchmarking', '198.51.100.1' => 'TEST-NET-2', '203.0.113.1' => 'TEST-NET-3',
      '224.0.0.1' => 'multicast', '239.255.255.250' => 'multicast', '240.0.0.1' => 'reserved',
      '255.255.255.255' => 'broadcast'
    }.each do |address, label|
      it "refuses IPv4 #{address} (#{label})" do
        expect(described_class.public_address?(address)).to be(false)
      end
    end

    # Guards: GLOBAL_UNICAST_IPV6 allow-list, BLOCKED_IPV6 and the IPv4 unwrap through IPAddr#native
    {
      '::' => 'unspecified', '::1' => 'loopback', 'fc00::1' => 'unique local', 'fd12:3456::1' => 'unique local',
      'fe80::1' => 'link-local', 'fe80::1%eth0' => 'link-local with zone', 'fec0::1' => 'site-local',
      'ff02::1' => 'multicast', '::ffff:127.0.0.1' => 'mapped loopback', '::ffff:10.0.0.1' => 'mapped private',
      '::ffff:a9fe:a9fe' => 'mapped metadata', '::127.0.0.1' => 'compatible loopback',
      '64:ff9b::7f00:1' => 'NAT64', '2001:db8::1' => 'documentation', '2002:7f00:1::' => '6to4', '2001::1' => 'Teredo'
    }.each do |address, label|
      it "refuses a host that resolves to IPv6 #{address} (#{label})" do
        stub_dns('v6.example.test' => [address])

        expect { described_class.resolve_public_address!('v6.example.test') }
          .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
      end
    end

    it 'refuses a value that is not an address' do
      expect(described_class.public_address?('not-an-ip')).to be(false)
    end

    it 'accepts public IPv4 and IPv6 addresses and a mapped public address' do
      expect(described_class.public_address?(public_ip)).to be(true)
      expect(described_class.public_address?('2606:4700:4700::1111')).to be(true)
      expect(described_class.public_address?('::ffff:93.184.216.34')).to be(true)
    end
  end

  describe '.call' do
    let(:ok) { { status: 200, body: 'PDF-DATA' } }

    around do |example|
      with_env('DOWNLOAD_MAX_BYTES' => nil, 'DOWNLOAD_DEADLINE_SECONDS' => nil) { example.run }
    end

    it 'downloads from a public address' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(ok)

      response = described_class.call(url, validate: true)

      expect(response.body).to eq('PDF-DATA')
      expect(WebMock).to have_requested(:get, url)
    end

    it 'pins the connection to the vetted address, so a second lookup cannot redirect it (DNS rebinding)' do
      answers = [[public_ip], ['10.0.0.5']]
      allow(described_class).to receive(:resolve) { answers.shift || ['10.0.0.5'] }
      stub_request(:get, url).to_return(ok)
      pinned = []
      allow_any_instance_of(Net::HTTP).to receive(:ipaddr=) { |_, value| pinned << value }

      described_class.call(url, validate: true)

      expect(pinned).to eq([public_ip])
      expect(described_class).to have_received(:resolve).once
    end

    it 'refuses when the first lookup is already private' do
      stub_dns('files.example.test' => ['10.0.0.5'])

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
      expect(WebMock).not_to have_requested(:get, url)
    end

    it 'refuses when ANY resolved address is private' do
      stub_dns('files.example.test' => [public_ip, '192.168.0.9'])

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
      expect(WebMock).not_to have_requested(:get, url)
    end

    it 'refuses a host that does not resolve' do
      stub_dns('files.example.test' => [])

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
    end

    %w[
      https://127.0.0.1/a https://10.1.2.3/a https://172.16.5.5/a https://192.168.1.1/a https://100.64.0.9/a
      https://169.254.169.254/latest/meta-data https://0.0.0.0/a https://224.0.0.1/a https://255.255.255.255/a
      https://[::1]/a https://[fc00::1]/a https://[fe80::1]/a https://[::ffff:127.0.0.1]/a
      https://[::ffff:a9fe:a9fe]/a https://[ff02::1]/a
    ].each do |literal|
      it "refuses the IP literal #{literal} without sending a request" do
        expect { described_class.call(literal, validate: true) }.to raise_error(described_class::UnableToDownload)
        expect(WebMock).not_to have_requested(:get, /./)
      end
    end

    it 'refuses a numeric host that the resolver reads as loopback or does not resolve' do
      expect { described_class.call('https://2130706433/a', validate: true) }
        .to raise_error(described_class::UnableToDownload)
      expect(WebMock).not_to have_requested(:get, /./)
    end

    it 'allows a public IP literal' do
      stub_request(:get, "https://#{public_ip}/a").to_return(ok)

      expect(described_class.call("https://#{public_ip}/a", validate: true).body).to eq('PDF-DATA')
    end

    it 'refuses a redirect into a private address and never requests it' do
      stub_dns('files.example.test' => [public_ip], 'internal.example.test' => ['10.0.0.5'])
      stub_request(:get, url).to_return(status: 302, headers: { 'Location' => 'https://internal.example.test/x' })
      stub_request(:get, 'https://internal.example.test/x').to_return(ok)

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
      expect(WebMock).not_to have_requested(:get, 'https://internal.example.test/x')
    end

    it 'refuses a redirect to the metadata address literal' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 301, headers: { 'Location' => 'https://169.254.169.254/latest' })

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
      expect(WebMock).not_to have_requested(:get, 'https://169.254.169.254/latest')
    end

    it 'refuses a redirect to an IPv6 literal without a lookup' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 302, headers: { 'Location' => 'https://[fd00::1]/x' })

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
      expect(WebMock).not_to have_requested(:get, 'https://[fd00::1]/x')
    end

    it 'vets an IP literal itself and never sends it to the resolver' do
      allow(described_class).to receive(:resolve).and_raise('the resolver must not be called for a literal')

      expect(described_class.resolve_public_address!(public_ip)).to eq(public_ip)
      expect(described_class.resolve_public_address!('[2606:4700:4700::1111]')).to eq('2606:4700:4700::1111')
      %w[10.0.0.1 169.254.169.254 [fd00::1] [::ffff:10.0.0.1]].each do |literal|
        expect { described_class.resolve_public_address!(literal) }
          .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
      end
      expect(described_class).not_to have_received(:resolve)
    end

    it 'refuses a redirect to plain http' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 302, headers: { 'Location' => 'http://files.example.test/x' })

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Only HTTPS/)
    end

    it 'follows a redirect to another public host, pinned again' do
      stub_dns('files.example.test' => [public_ip], 'cdn.example.test' => ['93.184.216.35'])
      stub_request(:get, url).to_return(status: 302, headers: { 'Location' => 'https://cdn.example.test/doc.pdf' })
      stub_request(:get, 'https://cdn.example.test/doc.pdf').to_return(ok)
      pinned = []
      allow_any_instance_of(Net::HTTP).to receive(:ipaddr=) { |_, value| pinned << value }

      expect(described_class.call(url, validate: true).body).to eq('PDF-DATA')
      expect(pinned).to eq([public_ip, '93.184.216.35'])
    end

    it 'stops after the redirect limit' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 302, headers: { 'Location' => url })

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Too many redirects/)
      expect(WebMock).to have_requested(:get, url).times(described_class::MAX_REDIRECTS + 1)
    end

    it 'refuses a body larger than the cap' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 200, body: 'x' * 20)

      with_env('DOWNLOAD_MAX_BYTES' => '10') do
        expect { described_class.call(url, validate: true) }
          .to raise_error(described_class::UnableToDownload, /too large/)
      end
    end

    it 'refuses when the declared length is above the cap' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 200, body: 'x', headers: { 'Content-Length' => '9999' })

      with_env('DOWNLOAD_MAX_BYTES' => '10') do
        expect { described_class.call(url, validate: true) }
          .to raise_error(described_class::UnableToDownload, /too large/)
      end
    end

    it 'accepts a body at the cap' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 200, body: 'x' * 10)

      with_env('DOWNLOAD_MAX_BYTES' => '10') do
        expect(described_class.call(url, validate: true).body.bytesize).to eq(10)
      end
    end

    it 'applies the size cap when validation is off too' do
      stub_request(:get, url).to_return(status: 200, body: 'x' * 20)

      with_env('DOWNLOAD_MAX_BYTES' => '10') do
        expect { described_class.call(url, validate: false) }
          .to raise_error(described_class::UnableToDownload, /too large/)
      end
    end

    it 'refuses when the overall deadline has already passed' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(ok)

      with_env('DOWNLOAD_DEADLINE_SECONDS' => '0') do
        expect { described_class.call(url, validate: true) }
          .to raise_error(described_class::UnableToDownload, /Timed out/)
      end
      expect(WebMock).not_to have_requested(:get, url)
    end

    it 'stops a download that runs past the deadline while streaming' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(ok)
      allow(described_class).to receive(:monotonic_now).and_return(0, 0, 1_000)

      expect { described_class.call(url, validate: true) }
        .to raise_error(described_class::UnableToDownload, /Timed out/)
    end

    it 'passes the open and read timeouts to the connection' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(ok)
      timeouts = []
      allow_any_instance_of(Net::HTTP).to receive(:open_timeout=) { |_, v| timeouts << [:open, v] }
      allow_any_instance_of(Net::HTTP).to receive(:read_timeout=) { |_, v| timeouts << [:read, v] }

      with_env('DOWNLOAD_OPEN_TIMEOUT_SECONDS' => '3', 'DOWNLOAD_READ_TIMEOUT_SECONDS' => '4') do
        described_class.call(url, validate: true)
      end

      expect(timeouts).to include([:open, 3.0], [:read, 4.0])
    end

    it 'turns a timeout into the download error' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_timeout

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
    end

    it 'turns a refused connection into the download error' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_raise(Errno::ECONNREFUSED)

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
    end

    it 'turns a TLS failure into the download error' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_raise(OpenSSL::SSL::SSLError)

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
    end

    it 'turns a lookup failure into the download error' do
      allow(described_class).to receive(:resolve).and_raise(SocketError)

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
    end

    it 'turns an HTTP error status into the download error' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_return(status: 404)

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
    end

    it 'turns a corrupt compressed response into the download error' do
      stub_dns('files.example.test' => [public_ip])
      stub_request(:get, url).to_raise(Zlib::DataError)

      expect { described_class.call(url, validate: true) }.to raise_error(described_class::UnableToDownload)
    end

    it 'gives the same error for a host that does not exist and one that resolves privately' do
      messages = %i[missing private].map do |kind|
        if kind == :missing
          allow(described_class).to receive(:resolve).and_raise(SocketError, 'getaddrinfo: Name or service not known')
        else
          allow(described_class).to receive(:resolve).and_return(['10.0.0.5'])
        end

        described_class.call(url, validate: true)
      rescue described_class::UnableToDownload => e
        e.message
      end

      expect(messages.uniq.size).to eq(1)
      expect(messages.first).to match(/Can't download from this address/)
      expect { described_class.validate_url!(url) }
        .to raise_error(described_class::UnableToDownload, /Can't download from this address/)
    end

    context 'with a server that answers slowly or without limit' do
      let(:server) { TCPServer.new('127.0.0.1', 0) }
      let(:threads) { [] }
      let(:server_url) { "http://127.0.0.1:#{server.addr[1]}/doc.pdf" }

      around do |example|
        example.run
      ensure
        threads.each(&:kill)
        server.close
      end

      def serve
        threads << Thread.new do
          client = server.accept
          client.readpartial(4096)
          yield client
        rescue SystemCallError, IOError
          nil
        ensure
          client&.close
        end
      end

      it 'ends a request whose headers trickle in, at the overall deadline' do
        serve do |client|
          client.write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nX-Pad: ")
          40.times do
            client.write('a')
            sleep 0.05
          end
          client.write("\r\n\r\nDATA")
        end

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        with_env('DOWNLOAD_DEADLINE_SECONDS' => '0.5') do
          expect { described_class.call(server_url, validate: false) }
            .to raise_error(described_class::UnableToDownload, /Timed out/)
        end

        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.8
      end

      it 'refuses many short header lines delivered in small batches' do
        serve do |client|
          client.write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n")
          batch = "X-Pad: aaaaaaaaaa\r\n" * 400
          200.times do
            client.write(batch)
            sleep 0.001
          end
          client.write("\r\nDATA")
        end

        expect { described_class.call(server_url, validate: false) }
          .to raise_error(described_class::UnableToDownload, /ConnectionFailed/)
      end

      it 'refuses a response header line that has no end in sight' do
        serve do |client|
          client.write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nX-Pad: #{'a' * 1_000_000}\r\n\r\nDATA")
        end

        expect { described_class.call(server_url, validate: false) }
          .to raise_error(described_class::UnableToDownload, /ConnectionFailed/)
      end
    end

    it 'does not check the address when validation is off' do
      stub_request(:get, 'https://10.0.0.5/a').to_return(ok)

      expect(described_class.call('https://10.0.0.5/a', validate: false).body).to eq('PDF-DATA')
    end

    it 'refuses a non-HTTPS URL when validating' do
      expect { described_class.call('http://files.example.test/a', validate: true) }
        .to raise_error(described_class::UnableToDownload, /Only HTTPS/)
    end
  end

  describe '.validate_url!' do
    it 'turns an unparsable URL into the download error' do
      expect { described_class.validate_url!('https://exa mple.test/a b') }
        .to raise_error(described_class::UnableToDownload)
    end
  end
end
