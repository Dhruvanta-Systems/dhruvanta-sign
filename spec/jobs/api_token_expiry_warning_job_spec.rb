# frozen_string_literal: true

RSpec.describe ApiTokenExpiryWarningJob do
  let(:user) { create(:user) }
  let(:lines) { [] }

  before { allow(Rails.logger).to receive(:warn) { |line| lines << line } }

  def warned
    lines.filter_map { |line| JSON.parse(line) if line.is_a?(String) && line.start_with?('{') }
  end

  it 'logs one structured line per token expiring within the window, without the secret' do
    soon = user.access_token.tap { |t| t.update!(expires_at: 3.days.from_now) }
    mcp = McpToken.create!(user:, name: 'x').tap { |t| t.update!(expires_at: 2.days.from_now) }

    described_class.new.perform

    expect(warned).to contain_exactly(
      a_hash_including('event' => 'api_token_expiring', 'kind' => 'api', 'token_id' => soon.id, 'user_id' => user.id),
      a_hash_including('event' => 'api_token_expiring', 'kind' => 'mcp', 'token_id' => mcp.id, 'user_id' => user.id)
    )
    expect(lines.join).not_to include(soon.token)
    expect(warned.first).to have_key('expires_at')
  end

  it 'skips tokens that are far from expiry, already expired, or archived' do
    user.access_token.update!(expires_at: 20.days.from_now)
    McpToken.create!(user:, name: 'old').update!(expires_at: 1.day.ago)
    McpToken.create!(user:, name: 'gone').update!(expires_at: 2.days.from_now, archived_at: Time.current)

    described_class.new.perform

    expect(warned).to be_empty
  end

  it 'honours API_TOKEN_EXPIRY_WARNING_DAYS' do
    user.access_token.update!(expires_at: 20.days.from_now)

    with_env('API_TOKEN_EXPIRY_WARNING_DAYS' => '30') { described_class.new.perform }

    expect(warned.size).to eq(1)
  end
end
