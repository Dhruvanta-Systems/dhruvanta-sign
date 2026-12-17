# frozen_string_literal: true

require 'rails_helper'

describe 'API and MCP token expiry' do
  include ActiveSupport::Testing::TimeHelpers

  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:access_token) { user.access_token }
  let(:ping) { { jsonrpc: '2.0', id: 1, method: 'ping' }.to_json }

  def api_get(token)
    get '/api/templates', headers: { 'X-Auth-Token' => token.token }
  end

  def mcp_ping(token)
    post '/mcp', params: ping, headers: { 'Authorization' => "Bearer #{token.token}", 'CONTENT_TYPE' => 'application/json' }
  end

  before { AccountConfig.create!(account:, key: AccountConfig::ENABLE_MCP_KEY, value: true) }

  it 'gives a new token a 30 day expiry by default' do
    expect(access_token.expires_at).to be_within(1.minute).of(30.days.from_now)
    expect(McpToken.create!(user:, name: 'x').expires_at).to be_within(1.minute).of(30.days.from_now)
  end

  it 'honours API_TOKEN_TTL_DAYS' do
    with_env('API_TOKEN_TTL_DAYS' => '7') do
      expect(AccessToken.create!(user: create(:user)).expires_at).to be_within(1.minute).of(7.days.from_now)
    end
  end

  it 'accepts a fresh token on the API and MCP' do
    api_get(access_token)
    expect(response).to have_http_status(:ok)

    mcp_ping(McpToken.create!(user:, name: 'x'))
    expect(response).to have_http_status(:ok)
  end

  it 'answers 401 with an expiry hint for an expired token on the API' do
    access_token.update!(expires_at: 1.minute.ago)

    api_get(access_token)

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body['code']).to eq('token_expired')
    expect(response.headers['WWW-Authenticate']).to include('invalid_token')
  end

  it 'answers 401 with an expiry hint for an expired token on the MCP' do
    mcp = McpToken.create!(user:, name: 'x')
    mcp.update!(expires_at: 1.minute.ago)

    mcp_ping(mcp)

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body['code']).to eq('token_expired')
  end

  it 'stops working when its time comes' do
    api_get(access_token)
    expect(response).to have_http_status(:ok)

    travel_to(31.days.from_now) do
      api_get(access_token)
      expect(response).to have_http_status(:unauthorized)
    end
  end

  it 'gives regenerating the token a fresh secret and a fresh expiry' do
    old_secret = access_token.token
    access_token.update!(expires_at: 1.minute.ago)
    sign_in(user)

    post '/settings/api'

    expect(access_token.reload.token).not_to eq(old_secret)
    expect(access_token.expires_at).to be_within(1.minute).of(30.days.from_now)

    reset!
    api_get(access_token)
    expect(response).to have_http_status(:ok)
  end

  it 'keeps a token that predates expiry working, and dates it on first use' do
    access_token.update_column(:expires_at, nil)

    api_get(access_token)

    expect(response).to have_http_status(:ok)
    expect(access_token.reload.expires_at).to be_within(1.minute).of(30.days.from_now)
  end
end
