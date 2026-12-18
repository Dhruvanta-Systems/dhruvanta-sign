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

  it 'refuses the old secret after the token is regenerated' do
    old_secret = access_token.token
    sign_in(user)

    post '/settings/api'
    reset!

    get '/api/templates', headers: { 'X-Auth-Token' => old_secret }
    expect(response).to have_http_status(:unauthorized)
  end

  it 'does not slide the expiry forward when the token is used' do
    first_expiry = access_token.expires_at

    travel_to(20.days.from_now) do
      api_get(access_token)
      expect(response).to have_http_status(:ok)
      expect(access_token.reload.expires_at).to be_within(1.second).of(first_expiry)
    end

    travel_to(31.days.from_now) do
      api_get(access_token)
      expect(response).to have_http_status(:unauthorized)
    end
  end

  it 'refuses the unexpired token of an archived user' do
    access_token
    user.update!(archived_at: Time.current)

    api_get(access_token)
    expect(response).to have_http_status(:unauthorized)

    mcp = McpToken.create!(user:, name: 'x')
    mcp_ping(mcp)
    expect(response).to have_http_status(:unauthorized)
  end

  it 'falls back to 30 days for a lifetime that is zero, negative or not a number' do
    ['0', '-1', 'abc', '', ' 7', '1.5'].each do |value|
      with_env('API_TOKEN_TTL_DAYS' => value) { expect(AccessToken.ttl).to eq(30.days), "for #{value.inspect}" }
    end
  end

  describe 'the migration' do
    it 'dates existing tokens at deploy time plus the lifetime and leaves archived MCP tokens undated' do
      require Rails.root.join('db/migrate/20261129120000_add_expiry_to_api_and_mcp_tokens.rb').to_s
      owner = create(:user)
      other = create(:user)
      migration = AddExpiryToApiAndMcpTokens.new
      connection = ActiveRecord::Base.connection

      ActiveRecord::Migration.suppress_messages do
        migration.migrate(:down)

        [owner, other].each_with_index do |u, i|
          connection.execute('INSERT INTO access_tokens (user_id, sha256, token, created_at, updated_at) ' \
                             "VALUES (#{u.id}, 'sha-#{i}', 'x', NOW(), NOW())")
        end
        connection.execute('INSERT INTO mcp_tokens (user_id, name, sha256, token_prefix, created_at, updated_at) ' \
                           "VALUES (#{owner.id}, 'live', 'm-live', 'abcde', NOW(), NOW())")
        connection.execute('INSERT INTO mcp_tokens (user_id, name, sha256, token_prefix, archived_at, created_at, updated_at) ' \
                           "VALUES (#{owner.id}, 'gone', 'm-gone', 'abcde', NOW(), NOW(), NOW())")

        migration.migrate(:up)
      end

      window = "expires_at BETWEEN NOW() + INTERVAL '30 days' - INTERVAL '1 minute' AND NOW() + INTERVAL '30 days' + INTERVAL '1 minute'"

      expect(connection.select_value("SELECT COUNT(*) FROM access_tokens WHERE #{window}")).to eq(2)
      expect(connection.select_value("SELECT COUNT(*) FROM mcp_tokens WHERE name = 'live' AND #{window}")).to eq(1)
      expect(connection.select_value("SELECT expires_at FROM mcp_tokens WHERE name = 'gone'")).to be_nil
    ensure
      AccessToken.reset_column_information
      McpToken.reset_column_information
    end
  end
end
