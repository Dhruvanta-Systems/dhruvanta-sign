# frozen_string_literal: true

Rack::Request.forwarded_priority = %i[x_forwarded]

module RackMultipartCharsetGuard
  private

  def find_encoding(enc)
    encoding = super

    allowed = [Encoding::UTF_8, Encoding::US_ASCII].include?(encoding)
    raise Rack::Utils::InvalidParameterError, 'Unsupported multipart charset' unless allowed

    encoding
  end
end

Rack::Multipart::Parser.prepend(RackMultipartCharsetGuard)
