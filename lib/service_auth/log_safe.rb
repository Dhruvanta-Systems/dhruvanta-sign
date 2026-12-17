# frozen_string_literal: true

module ServiceAuth
  # Builds log lines from values that come from a request or a token (a key id, a
  # subject, an error message). Every value is made valid UTF-8 and capped before it is
  # encoded, and the whole line is one JSON object, so a hostile value can neither raise
  # nor add a second line. Logging must never fail a request.
  module LogSafe
    MAX_LENGTH = 256

    module_function

    def value(raw)
      string = raw.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')

      string.length > MAX_LENGTH ? string[0, MAX_LENGTH] : string
    rescue StandardError
      '?'
    end

    # @return [String] one JSON object
    def line(**fields)
      fields.transform_values { |field| field.is_a?(String) || field.is_a?(Symbol) ? value(field) : field }.to_json
    rescue StandardError
      { event: 'log_error' }.to_json
    end
  end
end
