# frozen_string_literal: true

module Docuseal
  PRODUCT_URL = 'https://www.docuseal.com'
  PRODUCT_EMAIL_URL = ENV.fetch('PRODUCT_EMAIL_URL', PRODUCT_URL)
  NEWSLETTER_URL = "#{PRODUCT_URL}/newsletters".freeze
  PRODUCT_NAME = 'DocuSeal'
  DISPLAY_PRODUCT_NAME = 'Dhruvanta Sign'
  DISPLAY_SHORT_NAME = 'Dhruvanta Sign'
  DISPLAY_DESCRIPTION =
    'Dhruvanta Sign is a document signing app powered by DocuSeal for open-source document signing workflows.'
  HOST = ENV.fetch('HOST', 'localhost')
  DEFAULT_PROTOCOL = ENV['FORCE_SSL'].present? && ENV['FORCE_SSL'] != 'false' ? 'https' : 'http'
  DEFAULT_APP_URL = ENV.fetch('APP_URL') do
    HOST == 'localhost' ? 'http://localhost:3000' : "#{DEFAULT_PROTOCOL}://#{HOST}"
  end
  # AGPL-3.0 section 13: link to the Corresponding Source of this modified version.
  SOURCE_CODE_URL = ENV['SOURCE_CODE_URL'].to_s.strip.presence || 'https://github.com/Dhruvanta-Systems/dhruvanta-sign'
  GITHUB_URL = 'https://github.com/docusealco/docuseal'
  DISCORD_URL = 'https://discord.gg/qygYCDGck9'
  TWITTER_URL = 'https://twitter.com/docusealco'
  TWITTER_HANDLE = '@docusealco'
  CHATGPT_URL = "#{PRODUCT_URL}/chat".freeze
  APP_STORE_URL = 'https://apps.apple.com/us/app/docuseal-e-signature/id6823564236'
  GOOGLE_PLAY_URL = 'https://play.google.com/store/apps/details?id=com.docuseal.app'
  SUPPORT_EMAIL = 'support@docuseal.com'
  AATL_CERT_NAME = 'docuseal_aatl'
  CONSOLE_URL = if Rails.env.development?
                  'http://console.localhost.io:3001'
                elsif ENV['MULTITENANT'] == 'true'
                  "https://console.#{HOST}"
                else
                  'https://console.docuseal.com'
                end
  CLOUD_URL = if Rails.env.development?
                'http://localhost:3000'
              else
                'https://docuseal.com'
              end
  CDN_URL = if Rails.env.development?
              'http://localhost:3000'
            elsif ENV['MULTITENANT'] == 'true'
              "https://cdn.#{HOST}"
            else
              'https://cdn.docuseal.com'
            end

  CERTS = JSON.parse(ENV.fetch('CERTS', '{}'))
  TIMESERVER_URL = ENV.fetch('TIMESERVER_URL', nil)
  VERSION_FILE_PATH = Rails.root.join('.version')
  VERSION_FILE2_PATH = Rails.public_path.join('version')

  DEFAULT_URL_OPTIONS = {
    host: HOST,
    protocol: ENV['FORCE_SSL'].present? ? 'https' : 'http'
  }.freeze

  module_function

  def version
    @version ||=
      if VERSION_FILE_PATH.exist?
        VERSION_FILE_PATH.read.strip
      elsif VERSION_FILE2_PATH.exist?
        VERSION_FILE2_PATH.each_line.first.to_s.strip
      end
  end

  # Store listing for the "Install app" banner that signed-in phone browsers see.
  # MOBILE_APP_IOS_URL and MOBILE_APP_ANDROID_URL replace the listing for their platform.
  # Set one to an empty value to hide the banner on that platform, for an installation
  # that publishes no app of its own. Unset keeps the default listing.
  def mobile_app_url(os)
    key, default =
      if os.to_s == 'ios'
        ['MOBILE_APP_IOS_URL', APP_STORE_URL]
      else
        ['MOBILE_APP_ANDROID_URL', GOOGLE_PLAY_URL]
      end

    return default unless ENV.key?(key)

    ENV[key].to_s.strip.presence
  end

  # SUPPORT_EMAIL, DISCORD_URL, CHATGPT_URL and NEWSLETTER_URL replace the address of that
  # name. Set one to an empty value to hide it everywhere. Unset keeps the default.
  def support_email
    env_or_default('SUPPORT_EMAIL', SUPPORT_EMAIL)
  end

  def discord_url
    OperatorNotice.https_url(env_or_default('DISCORD_URL', DISCORD_URL))
  end

  def chatgpt_url
    OperatorNotice.https_url(env_or_default('CHATGPT_URL', CHATGPT_URL))
  end

  # nil also removes the newsletter page and its route.
  def newsletter_url
    env_or_default('NEWSLETTER_URL', NEWSLETTER_URL)
  end

  def env_or_default(key, default)
    return default unless ENV.key?(key)

    ENV[key].to_s.strip.presence
  end

  # The help step of the account tour names the support address, and the AI assistant only
  # where there is a link to one. Without a support address the step is left out.
  def app_tour_texts(texts)
    email_only = texts[:support_email_description]
    texts = texts.except(:support_email_description)
    description = chatgpt_url ? texts[:support_description]&.gsub(SUPPORT_EMAIL, '%{email}') : email_only

    return texts.except(:support_description) unless support_email && description

    texts.merge(support_description: description.gsub('%{email}') { support_email })
  end

  SIGNATURE_REASON_LIMIT = 200

  # SIGNATURE_REASON replaces the reason written inside PDF signatures made from now on:
  # plain text, cut at SIGNATURE_REASON_LIMIT characters. Signed files never change.
  def signature_reason(default)
    ENV['SIGNATURE_REASON'].to_s.squish.first(SIGNATURE_REASON_LIMIT).presence || default
  end

  def multitenant?
    ENV['MULTITENANT'] == 'true'
  end

  def advanced_formats?
    multitenant?
  end

  def demo?
    ENV['DEMO'] == 'true'
  end

  def active_storage_public?
    ENV['ACTIVE_STORAGE_PUBLIC'] == 'true'
  end

  def default_pkcs
    return if Docuseal::CERTS['enabled'] == false

    @default_pkcs ||= GenerateCertificate.load_pkcs(Docuseal::CERTS)
  end

  def fulltext_search?
    return @fulltext_search unless @fulltext_search.nil?

    @fulltext_search =
      if SearchEntry.table_exists?
        Docuseal.multitenant? || AccountConfig.exists?(key: :fulltext_search, value: true)
      else
        false
      end
  end

  def enable_pwa?
    true
  end

  def pdf_format
    @pdf_format ||= ENV['PDF_FORMAT'].to_s.downcase
  end

  def trusted_certs
    @trusted_certs ||=
      ENV['TRUSTED_CERTS'].to_s.gsub('\\n', "\n").split("\n\n").map do |base64|
        OpenSSL::X509::Certificate.new(base64)
      end
  end

  def default_url_options
    return DEFAULT_URL_OPTIONS if multitenant?

    @default_url_options ||= begin
      value = ENV['APP_URL'].presence
      value ||= find_app_url_config
      value ||= host_default_app_url
      url = Addressable::URI.parse(value)
      { host: url.host, port: url.port, protocol: url.scheme }.compact
    end
  end

  def host_default_app_url
    host = ENV['HOST'].to_s.strip
    return DEFAULT_APP_URL if host.blank? || host == 'localhost'

    proto = ENV['FORCE_SSL'].present? && ENV['FORCE_SSL'] != 'false' ? 'https' : 'http'
    "#{proto}://#{host}"
  end

  def find_app_url_config
    return unless defined?(EncryptedConfig)

    EncryptedConfig.find_by(key: EncryptedConfig::APP_URL_KEY)&.value
  rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::NoDatabaseError, ActiveRecord::StatementInvalid
    nil
  end

  def apply_default_url_options!
    return if Rails.env.test?

    opts = default_url_options
    return if opts[:host].blank?

    Rails.application.routes.default_url_options = opts
    ActionController::Base.default_url_options = opts
    ActionController::API.default_url_options = opts
    ActionMailer::Base.default_url_options = opts
    ActiveStorage::Current.url_options = opts if defined?(ActiveStorage::Current)
  end

  def product_name
    PRODUCT_NAME
  end

  def display_product_name
    DISPLAY_PRODUCT_NAME
  end

  def display_short_name
    DISPLAY_SHORT_NAME
  end

  def display_title
    "#{display_product_name} | Secure Document Signing"
  end

  def display_description
    DISPLAY_DESCRIPTION
  end

  def refresh_default_url_options!
    @default_url_options = nil
    apply_default_url_options!
  end
end
