# frozen_string_literal: true

require 'rails_helper'

# SIGNING_NOTICE_*: the operator's own notice on the pages people sign on.
RSpec.describe 'Signing notice' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: user) }
  let(:notice_env) do
    { 'SIGNING_NOTICE_TEXT' => 'We record <b>each</b> step.',
      'SIGNING_NOTICE_LINK_URL' => 'https://example.test/privacy',
      'SIGNING_NOTICE_LINK_LABEL' => nil }
  end

  def notice
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css('#signing_notice')
  end

  it 'is shown when the document opens, before the first page, as plain text with a link' do
    with_env(notice_env) { get "/s/#{submission.submitters.first.slug}" }

    expect(notice.text.squish).to eq('We record <b>each</b> step. Privacy')
    expect(notice.at_css('a')['href']).to eq('https://example.test/privacy')
    expect(response.body.index('id="signing_notice"')).to be < response.body.index('<page-container')
  end

  it 'is shown on the start page of a shared link' do
    template.update!(shared_link: true)

    with_env(notice_env) { get "/d/#{template.slug}" }

    expect(notice.text).to include('We record')
  end

  it 'is shown on the page that draws a signature on a phone' do
    submitter = submission.submitters.first
    field = submission.template.fields.find { |f| f['type'] == 'signature' }

    with_env(notice_env) { get "/p/#{submitter.slug}", params: { f: field['uuid'].first(8) } }

    expect(notice.text).to include('We record')
  end

  it 'is shown on the e-mail code page of a shared link' do
    template.update!(shared_link: true, preferences: { 'shared_link_2fa' => true })

    with_env(notice_env) do
      put "/d/#{template.slug}", params: { submitter: { email: 'signer@example.test' } }
    end

    expect(notice.text).to include('We record')
  end

  it 'is absent without a text' do
    with_env(notice_env.merge('SIGNING_NOTICE_TEXT' => ' ')) { get "/s/#{submission.submitters.first.slug}" }

    expect(notice).to be_nil
  end

  it 'has no link unless the address is https' do
    ['http://example.test/', 'javascript:alert(1)', "https://example.test/\njavascript:alert(1)", ''].each do |url|
      with_env(notice_env.merge('SIGNING_NOTICE_LINK_URL' => url)) { get "/s/#{submission.submitters.first.slug}" }

      expect(notice.at_css('a')).to be_nil
    end
  end
end
