# frozen_string_literal: true

# An operator's own notice for people who sign (for example what is recorded and who
# receives it), shown at the top of every signing page. Plain text plus one link.
#
#   SIGNING_NOTICE_TEXT        the sentence; empty = no notice
#   SIGNING_NOTICE_LINK_URL    https address of the full text (optional)
#   SIGNING_NOTICE_LINK_LABEL  text of the link (default "Privacy")
module SigningNotice
  module_function

  def text
    ENV['SIGNING_NOTICE_TEXT'].to_s.squish.presence
  end

  def link_url
    url = ENV['SIGNING_NOTICE_LINK_URL'].to_s.strip

    url if url.match?(%r{\Ahttps://[^\s/]+(/\S*)?\z})
  end

  def link_label
    ENV['SIGNING_NOTICE_LINK_LABEL'].to_s.squish.presence || 'Privacy'
  end
end
