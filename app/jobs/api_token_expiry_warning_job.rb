# frozen_string_literal: true

# Logs one structured WARN line for every API and MCP token that expires within
# API_TOKEN_EXPIRY_WARNING_DAYS days (default 7), so an expiry is never a surprise.
# A line carries the token id, its owner and the date, never the secret.
class ApiTokenExpiryWarningJob
  include Sidekiq::Job

  DEFAULT_WARNING_DAYS = 7

  def self.warning_days
    days = ENV.fetch('API_TOKEN_EXPIRY_WARNING_DAYS', nil).to_s

    days.match?(/\A[1-9]\d*\z/) ? days.to_i : DEFAULT_WARNING_DAYS
  end

  def perform
    window = Time.current..self.class.warning_days.days.from_now

    AccessToken.where(expires_at: window).find_each { |token| warn_about('api', token) }
    McpToken.active.where(expires_at: window).find_each { |token| warn_about('mcp', token) }
  end

  private

  def warn_about(kind, token)
    Rails.logger.warn({ event: 'api_token_expiring', kind:, token_id: token.id, user_id: token.user_id,
                        expires_at: token.expires_at.utc.iso8601 }.to_json)
  end
end
