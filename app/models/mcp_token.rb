# frozen_string_literal: true

# == Schema Information
#
# Table name: mcp_tokens
#
#  id           :bigint           not null, primary key
#  archived_at  :datetime
#  name         :string           not null
#  sha256       :string           not null
#  token_prefix :string           not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  user_id      :bigint           not null
#
# Indexes
#
#  index_mcp_tokens_on_sha256   (sha256) UNIQUE
#  index_mcp_tokens_on_user_id  (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class McpToken < ApplicationRecord
  TOKEN_LENGTH = 43

  belongs_to :user

  before_validation :set_sha256_and_token_prefix, on: :create

  attribute :token, :string, default: -> { SecureRandom.base58(TOKEN_LENGTH) }
  attribute :expires_at, :datetime, default: -> { AccessToken.ttl.from_now }

  # A token that predates expiry (no date yet) is given one the first time it is used.
  def stamp_expiry!
    update_column(:expires_at, AccessToken.ttl.from_now) if expires_at.nil?
  end

  scope :active, -> { where(archived_at: nil) }
  scope :unexpired, -> { where(expires_at: nil).or(where(expires_at: Time.current..)) }

  private

  def set_sha256_and_token_prefix
    self.sha256 = Digest::SHA256.hexdigest(token)
    self.token_prefix = token[0, 5]
  end
end
