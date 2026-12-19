# frozen_string_literal: true

require 'rails_helper'

# The "Install app" banner a signed-in phone browser sees (shared/_mobile_app_alert).
# MOBILE_APP_ANDROID_URL / MOBILE_APP_IOS_URL replace the store listing; an empty
# value hides the banner on that platform; unset keeps the default listing.
RSpec.describe 'Mobile app banner' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }

  let(:android_agent) do
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) ' \
      'Chrome/126.0.0.0 Mobile Safari/537.36'
  end
  let(:ios_agent) do
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) ' \
      'Version/17.5 Mobile/15E148 Safari/604.1'
  end

  def banner_link(agent)
    sign_in user
    get '/settings/profile', headers: { 'User-Agent' => agent }
    expect(response).to have_http_status(:ok)

    banner = Nokogiri::HTML(response.body).at_css('#mobile_app_alert')
    banner&.at_css('a.link')
  end

  it 'links the default listing when no override is set' do
    with_env('MOBILE_APP_ANDROID_URL' => nil, 'MOBILE_APP_IOS_URL' => nil) do
      expect(banner_link(android_agent)['href']).to eq(Docuseal::GOOGLE_PLAY_URL)
      expect(banner_link(ios_agent)['href']).to eq(Docuseal::APP_STORE_URL)
    end
  end

  it 'links the configured listing when an override is set' do
    with_env('MOBILE_APP_ANDROID_URL' => 'https://example.test/android',
             'MOBILE_APP_IOS_URL' => 'https://example.test/ios') do
      expect(banner_link(android_agent)['href']).to eq('https://example.test/android')
      expect(banner_link(ios_agent)['href']).to eq('https://example.test/ios')
    end
  end

  it 'shows no banner on a platform whose override is empty' do
    with_env('MOBILE_APP_ANDROID_URL' => '', 'MOBILE_APP_IOS_URL' => nil) do
      expect(banner_link(android_agent)).to be_nil
      expect(banner_link(ios_agent)['href']).to eq(Docuseal::APP_STORE_URL)
    end
  end

  it 'shows no banner on either platform when both overrides are empty' do
    with_env('MOBILE_APP_ANDROID_URL' => ' ', 'MOBILE_APP_IOS_URL' => '') do
      expect(banner_link(android_agent)).to be_nil
      expect(banner_link(ios_agent)).to be_nil
    end
  end
end
