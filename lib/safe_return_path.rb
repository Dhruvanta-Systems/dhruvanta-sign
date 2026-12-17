# frozen_string_literal: true

# Accepts only a path on this application as a place to send a person back to after an
# action (sign-in, sharing). It is a positive check: anything that is not clearly one
# local path, before or after parsing and percent-decoding, is refused.
module SafeReturnPath
  # Controls, space and DEL anywhere, and backslashes (browsers treat them as "/").
  FORBIDDEN = /[\u0000- \u007f\\]/

  module_function

  # @return [String, nil] the path and query to redirect to, or nil when `value` is not safe
  def call(value)
    raw = value.to_s
    return unless raw.start_with?('/') && !raw.start_with?('//') && !raw.match?(FORBIDDEN) && raw.ascii_only?

    uri = URI.parse(raw)
    return if uri.scheme || uri.host || uri.userinfo || uri.opaque
    return unless local_path?(uri.path)

    uri.query ? "#{uri.path}?#{uri.query}" : uri.path
  rescue URI::InvalidURIError
    nil
  end

  # `path` as a browser will finally read it must be one path starting with a single "/".
  def local_path?(path)
    decoded = URI.decode_www_form_component(path.to_s.gsub('+', '%2B'))

    path.to_s.start_with?('/') && !path.start_with?('//') && !decoded.start_with?('//') && !decoded.match?(FORBIDDEN)
  rescue ArgumentError
    false
  end
end
