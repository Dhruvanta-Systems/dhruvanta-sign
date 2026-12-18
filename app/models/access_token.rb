# frozen_string_literal: true

# == Schema Information
#
# Table name: access_tokens
#
#  id         :bigint           not null, primary key
#  sha256     :text             not null
#  token      :text             not null
#  created_at :datetime         not null
#  expires_at :datetime
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_access_tokens_on_sha256   (sha256) UNIQUE
#  index_access_tokens_on_user_id  (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class AccessToken < ApplicationRecord
  TOKEN_LENGTH = 43

  DEFAULT_TTL_DAYS = 30

  belongs_to :user

  scope :unexpired, -> { where(expires_at: nil).or(where(expires_at: Time.current..)) }

  # How long a new token lives: API_TOKEN_TTL_DAYS days (default 30).
  def self.ttl
    days = ENV.fetch('API_TOKEN_TTL_DAYS', nil).to_s

    (days.match?(/\A[1-9]\d*\z/) ? days.to_i : DEFAULT_TTL_DAYS).days
  end

  before_validation :set_sha256

  attribute :token, :string, default: -> { SecureRandom.base58(TOKEN_LENGTH) }
  attribute :expires_at, :datetime, default: -> { AccessToken.ttl.from_now }

  encrypts :token

  # A new secret with a fresh expiry.
  def regenerate!
    update!(token: SecureRandom.base58(TOKEN_LENGTH), expires_at: self.class.ttl.from_now)
  end

  # A token that predates expiry (no date yet) is given one the first time it is used.
  def stamp_expiry!
    update_column(:expires_at, self.class.ttl.from_now) if expires_at.nil?
  end

  private

  def set_sha256
    self.sha256 = Digest::SHA256.hexdigest(token)
  end
end
