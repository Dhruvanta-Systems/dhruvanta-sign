# frozen_string_literal: true

# API and MCP tokens expire (API_TOKEN_TTL_DAYS, default 30). Tokens that exist now get
# an expiry of deploy time plus the lifetime, so nothing stops working at deploy. A token
# that still has no date (created by an older process during a rolling deploy) is dated
# on first use.
#
# Roll back by deploying the previous image and keeping the columns. Do NOT run `down`:
# dropping the columns and migrating up again dates every token afresh, which revives
# tokens that had already expired.
class AddExpiryToApiAndMcpTokens < ActiveRecord::Migration[8.1]
  def up
    # Fail fast instead of hanging the boot behind a long transaction (for example a backup).
    execute "SET LOCAL lock_timeout = '5s'"

    days = ENV.fetch('API_TOKEN_TTL_DAYS', '').match?(/\A[1-9]\d*\z/) ? ENV.fetch('API_TOKEN_TTL_DAYS').to_i : 30

    add_column :access_tokens, :expires_at, :datetime
    add_column :mcp_tokens, :expires_at, :datetime

    execute "UPDATE access_tokens SET expires_at = NOW() + INTERVAL '#{days} days'"
    execute "UPDATE mcp_tokens SET expires_at = NOW() + INTERVAL '#{days} days' WHERE archived_at IS NULL"
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"

    remove_column :mcp_tokens, :expires_at
    remove_column :access_tokens, :expires_at
  end
end
