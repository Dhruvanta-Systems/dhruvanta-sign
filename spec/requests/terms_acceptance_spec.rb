# frozen_string_literal: true

require 'rails_helper'

# TERMS_VERSION: signed-in people accept before anything that uploads, creates or sends.
RSpec.describe 'Accept step' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: user) }
  let(:env) do
    { 'TERMS_VERSION' => '2026-01', 'TERMS_TEXT' => 'I agree <b>fully</b>.', 'TERMS_URL' => 'https://example.test/terms',
      'TERMS_PRIVACY_URL' => 'javascript:alert(1)' }
  end
  let(:html) { { 'Accept' => 'text/html' } }
  let(:token) { { 'x-auth-token': user.access_token.token } }

  around { |example| with_env(env) { example.run } }

  def send_from_web
    post "/templates/#{template.id}/submissions", params: { emails: 'signer@example.test' }, headers: html
  end

  def accept(version = '2026-01')
    post '/accept_terms', params: { version:, accept: '1' }
  end

  def refused
    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body['code']).to eq('terms_acceptance_required')
  end

  context 'with a signed-in person' do
    before { sign_in(user) }

    it 'sends them to the page instead of creating, and lets them through once accepted' do
      expect { send_from_web }.not_to change(Submission, :count)
      expect(response).to redirect_to(%r{/accept_terms})

      accept
      expect(TermsAcceptance.sole).to have_attributes(user_id: user.id, version: '2026-01')

      expect { send_from_web }.to change(Submission, :count).by(1)
    end

    it 'shows the text as plain text and only https links' do
      get '/accept_terms'

      page = Nokogiri::HTML(response.body).at_css('#terms_acceptance')
      expect(page.text).to include('I agree <b>fully</b>.')
      expect(page.css('a[target=_blank]').pluck('href')).to eq(['https://example.test/terms'])
    end

    it 'needs the box, and the version in force' do
      post '/accept_terms', params: { version: '2026-01' }
      accept('2025-01')

      expect(TermsAcceptance.count).to eq(0)
    end

    it 'asks again for a new version' do
      accept

      with_env('TERMS_VERSION' => '2026-02') do
        expect { send_from_web }.not_to change(Submission, :count)
      end
    end

    it 'covers uploads and other writes' do
      file = Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/sample-document.pdf'), 'application/pdf')

      post '/templates_upload', params: { files: [file] }, headers: html
      expect(response).to redirect_to(%r{/accept_terms})

      # An upload by script, with the header the editor sends.
      post "/templates/#{template.id}/documents", params: { files: [file] }, headers: { 'Accept' => 'application/json' }
      refused

      post "/submitters/#{submission.submitters.first.id}/send_email", headers: html
      expect(response).to redirect_to(%r{/accept_terms})

      get "/templates/#{template.id}/edit", headers: html
      expect(response).to redirect_to(%r{/accept_terms})
    end

    it 'keeps reading, deleting and signing out' do
      get "/templates/#{template.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('id="terms_banner"')

      delete "/templates/#{template.id}", params: { permanently: true }
      expect(Template.exists?(template.id)).to be(false)

      delete destroy_user_session_path
      expect(response.location).not_to include('accept_terms')
    end

    it 'does nothing when unset' do
      with_env('TERMS_VERSION' => nil) do
        expect { send_from_web }.to change(Submission, :count).by(1)

        get '/accept_terms'
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  it 'asks a member before the start page of a template that is not shared creates anything' do
    sign_in(user)
    template.update!(shared_link: false)

    expect do
      put "/d/#{template.slug}", params: { submitter: { email: 'signer@example.test' } }, headers: html
    end.not_to change(Submission, :count)
    expect(response).to redirect_to(%r{/accept_terms})
  end

  it 'does not ask on a shared link, also a signed-in person' do
    sign_in(user)
    template.update!(shared_link: true)

    expect do
      put "/d/#{template.slug}", params: { submitter: { email: 'signer@example.test' } }, headers: html
    end.to change(Submission, :count).by(1)
  end

  it 'refuses to start without an https address of the terms' do
    [nil, 'http://example.test/terms'].each do |url|
      with_env('TERMS_URL' => url) { expect { TermsOfUse.verify! }.to raise_error(TermsOfUse::ConfigurationError) }
    end

    expect { TermsOfUse.verify! }.not_to raise_error
    with_env('TERMS_VERSION' => nil, 'TERMS_URL' => nil) { expect { TermsOfUse.verify! }.not_to raise_error }
  end

  it 'never asks a signer without an account' do
    put "/s/#{submission.submitters.first.slug}", params: { values: {} }

    expect(response.location.to_s).not_to include('accept_terms')
    expect(response).not_to have_http_status(:forbidden)
  end

  it 'refuses API writes with a code, but not reads or deletes' do
    post "/api/templates/#{template.id}/clone", headers: token
    refused

    post '/api/tools/merge', headers: token
    refused

    get '/api/templates', headers: token
    expect(response).to have_http_status(:ok)

    delete "/api/templates/#{template.id}", headers: token
    expect(response).to have_http_status(:ok)
  end

  it 'lets the API write after the person accepted' do
    TermsOfUse.accept!(user)

    post "/api/templates/#{template.id}/clone", headers: token

    expect(response).to have_http_status(:ok)
  end

  it 'covers a test mode token with the acceptance of the live account' do
    tester = Accounts.find_or_create_testing_user(user.account)
    expect(TermsOfUse.pending?(tester)).to be(true)

    TermsOfUse.accept!(user)

    expect(TermsOfUse.pending?(tester)).to be(false)
  end

  it 'refuses the MCP write tools only' do
    create(:account_config, account:, key: AccountConfig::ENABLE_MCP_KEY, value: true)
    mcp_token = user.mcp_tokens.create!(name: 'spec')
    headers = { 'Authorization' => "Bearer #{mcp_token.token}" }
    call = lambda do |name|
      post '/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/call',
                             params: { name:, arguments: { name: 'x', q: 'x' } } }.to_json, headers:
    end

    expect { call.call('create_template') }.not_to change(Template, :count)
    expect(response.parsed_body.dig('error', 'data', 'code')).to eq('terms_acceptance_required')

    call.call('search_templates')
    expect(response).to have_http_status(:ok)
  end
end
