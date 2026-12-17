# frozen_string_literal: true

# Return paths for any code that redirects to a caller-supplied location. Reuse these
# in the spec of every such entry point.
module SafeReturnPathCorpus
  REFUSED = [
    '//evil.com', '/\\evil.com', '/%5Cevil', '/%09/evil.com', "/\t/evil.com", "/\r/evil.com", "/\r\n/x",
    '/%00x', 'https://evil.com', 'http:/evil.com', 'javascript:alert(1)', '/%2F/evil.com', '///evil.com', ' /x',
    '', nil, "/a\u0000b", '/é'
  ].freeze

  ACCEPTED = {
    '/dashboard' => '/dashboard',
    '/templates/1?x=1' => '/templates/1?x=1',
    '/s/abc' => '/s/abc',
    '/s/abc#frag' => '/s/abc'
  }.freeze
end
