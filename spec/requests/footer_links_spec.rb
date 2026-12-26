# frozen_string_literal: true

require 'rails_helper'

# FOOTER_LINK_1..3_LABEL / _URL.
RSpec.describe 'Footer links' do
  let(:user) { create(:user, account: create(:account)) }
  let(:env) do
    { 'FOOTER_LINK_1_LABEL' => 'Terms', 'FOOTER_LINK_1_URL' => 'https://example.test/terms',
      'FOOTER_LINK_2_LABEL' => 'Bad', 'FOOTER_LINK_2_URL' => 'javascript:alert(1)',
      'FOOTER_LINK_3_LABEL' => nil, 'FOOTER_LINK_3_URL' => 'https://example.test/x',
      'FOOTER_LINK_4_LABEL' => 'Fourth', 'FOOTER_LINK_4_URL' => 'https://example.test/4' }
  end

  def links
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css('#footer_links a').map { |a| [a.text, a['href']] }
  end

  before { sign_in(user) }

  it 'shows only complete https links, at most three' do
    with_env(env) { get '/settings/profile' }

    expect(links).to eq([['Terms', 'https://example.test/terms']])
  end

  it 'shows none when unset' do
    with_env(env.transform_values { nil }) { get '/settings/profile' }

    expect(links).to be_empty
  end
end
