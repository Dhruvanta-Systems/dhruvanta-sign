# frozen_string_literal: true

# An operator's own short text: plain text plus one https link, read from the environment.
# For a prefix such as SENDER_NOTICE:
#
#   SENDER_NOTICE_TEXT        the sentence; empty = nothing is shown
#   SENDER_NOTICE_LINK_URL    https address of the full text (optional)
#   SENDER_NOTICE_LINK_LABEL  text of the link (default "Privacy")
#
# SENDER_NOTICE is shown beside the send buttons, DELETE_NOTICE in the confirmation of a
# permanent delete of a template or a document.
module OperatorNotice
  module_function

  def text(prefix)
    ENV["#{prefix}_TEXT"].to_s.squish.presence
  end

  def link_url(prefix)
    https_url(ENV.fetch("#{prefix}_LINK_URL", nil))
  end

  def link_label(prefix, default = 'Privacy')
    ENV["#{prefix}_LINK_LABEL"].to_s.squish.presence || default
  end

  def https_url(value)
    url = value.to_s.strip

    url if url.match?(%r{\Ahttps://[^\s/]+(/\S*)?\z})
  end

  # A browser confirmation is plain text, so the address is written out.
  def confirmation(question, prefix = 'DELETE_NOTICE')
    return question unless text(prefix)

    link = "#{link_label(prefix)}: #{link_url(prefix)}" if link_url(prefix)

    [question, text(prefix), link].compact.join("\n\n")
  end
end
