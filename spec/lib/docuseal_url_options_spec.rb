# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Docuseal do
  describe 'Docuseal.default_url_options' do
    it 'uses configured APP_URL and emits no localhost in proxy URLs' do
      with_env('APP_URL' => 'https://sign.example.com', 'HOST' => 'sign.example.com',
               'FORCE_SSL' => 'true') do
        described_class.refresh_default_url_options!

        expect(described_class.default_url_options).to eq({ host: 'sign.example.com', protocol: 'https' })

        user = create(:user)
        template = create(:template, account: user.account, author: user, attachment_count: 0)
        blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('%PDF-1.4 fake'), filename: 'signed.pdf',
                                                      content_type: 'application/pdf')
        template.documents.attach(blob)

        proxy_url = ActiveStorage::Blob.proxy_url(blob, expires_at: 1.hour.from_now)
        expect(proxy_url).to start_with('https://sign.example.com/file/')
        expect(proxy_url).not_to include('localhost')
      end
    ensure
      described_class.refresh_default_url_options!
    end
  end
end
