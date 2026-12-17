# frozen_string_literal: true

# == Schema Information
#
# Table name: account_invitations
#
#  id                 :bigint           not null, primary key
#  accepted_at        :datetime
#  email              :string           not null
#  expires_at         :datetime         not null
#  role               :string           not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  account_id         :bigint           not null
#  accepted_user_id   :bigint
#  invited_by_user_id :bigint
#
# Indexes
#
#  index_account_invitations_on_account_id          (account_id)
#  index_account_invitations_on_account_id_and_email_pending (account_id,email) UNIQUE WHERE (accepted_at IS NULL)
#  index_account_invitations_on_email               (email)
#  index_account_invitations_on_invited_by_user_id  (invited_by_user_id)
#
# Foreign Keys
#
#  fk_rails_...  (account_id => accounts.id)
#  fk_rails_...  (invited_by_user_id => users.id)
#
# An invitation to join an account, used with AUTH_MODE=external. There is no token
# and no link to follow: after signing in through the OpenID Connect provider (the
# id_token must assert a verified address) the person sees the invitations addressed
# to their email and chooses to accept or decline each one. Nobody is ever added to
# an account without accepting (see PendingInvitationsController). It is used once
# and expires.
class AccountInvitation < ApplicationRecord
  DEFAULT_TTL_DAYS = 7
  ROLES = [User::ADMIN_ROLE, User::EDITOR_ROLE, User::VIEWER_ROLE].freeze

  belongs_to :account
  belongs_to :invited_by_user, class_name: 'User', optional: true

  normalizes :email, with: ->(value) { value.to_s.strip.downcase }

  validates :email, presence: true, format: { with: User::VALIDATE_EMAIL_REGEXP }
  validates :role, inclusion: { in: ROLES }
  validate :email_not_taken, on: :create

  class NotAcceptable < StandardError; end

  before_validation { self.expires_at ||= self.class.ttl.from_now }

  scope :pending, -> { where(accepted_at: nil).where(expires_at: Time.current..) }

  def self.ttl
    days = ENV.fetch('INVITATION_TTL_DAYS', nil).to_s
    (days.match?(/\A[1-9]\d*\z/) ? days.to_i : DEFAULT_TTL_DAYS).days
  end

  # Creates the invitation, replacing an earlier unused one from the SAME account for
  # the same email (so re-inviting renews it). Other accounts' invitations are left alone.
  def self.invite!(account:, email:, role:, invited_by: nil)
    transaction do
      where(account_id: account.id, email: email.to_s.strip.downcase, accepted_at: nil).delete_all

      create!(account:, email:, role:, invited_by_user: invited_by)
    end
  end

  # The pending invitations addressed to `email`.
  def self.pending_for(email)
    pending.where(email: email.to_s.strip.downcase).order(:id)
  end

  # A signed-in person accepts. They move into the inviting account with the invited
  # role and the invitation is used up, in one transaction. `verified_email` is the
  # address the provider verified at their sign-in; the invitation must be for it (the
  # stored address is not consulted). Because their documents stay with their account,
  # the move is allowed only while their current account is still the empty one made at
  # first sign-in; that account is then deleted and their API and MCP tokens (minted for
  # it) are revoked. The row is locked so it cannot be used twice.
  def accept!(user, verified_email)
    transaction do
      lock!
      ensure_available!(verified_email)
      raise NotAcceptable, 'You are already a member of this account.' if user.account_id == account_id

      old_account = user.account
      unless self.class.empty_account?(old_account, user)
        raise NotAcceptable, 'Your account has documents or settings. Delete or export them before joining another account.'
      end

      Extensions::Gate.check_resource!(account_id, :users)
      user.update!(account_id:, role:)
      AccessToken.where(user_id: user.id).destroy_all
      McpToken.where(user_id: user.id).destroy_all
      old_account.reload.destroy!
      mark_accepted!(user)
    end

    user
  end

  # A person with no account yet (their verified sign-in was held) accepts: the user is
  # created directly in the inviting account, bound to the provider identity.
  def accept_new!(verified_email:, first_name:, last_name:, **identity)
    user = nil

    transaction do
      lock!
      ensure_available!(verified_email)
      raise NotAcceptable, 'This email address already has an account.' if User.exists?(email:)

      user = User.create!(account:, email:, first_name:, last_name:, password: SecureRandom.hex(32), role:, **identity)
      mark_accepted!(user)
    end

    user
  end

  # True when `account` holds nothing but `user` and the defaults made at first sign-in.
  def self.empty_account?(account, user)
    account.templates.none? && account.submissions.none? && account.submitters.none? && account.webhook_urls.none? &&
      account.account_configs.none? && account.encrypted_configs.none? && account.email_messages.none? &&
      account.account_linked_accounts.none? && account.linked_account_accounts.none? && account.account_invitations.none? &&
      account.template_folders.where.not(name: TemplateFolder::DEFAULT_NAME).none? &&
      !User.where(account_id: account.id).where.not(id: user.id).exists?
  end

  def expired?
    expires_at <= Time.current
  end

  private

  def ensure_available!(verified_email)
    return if accepted_at.nil? && !expired? && verified_email.to_s.strip.downcase == email

    raise NotAcceptable, 'This invitation is no longer available.'
  end

  def mark_accepted!(user)
    update!(accepted_at: Time.current, accepted_user_id: user.id)
  end

  def email_not_taken
    errors.add(:email, :taken) if User.exists?(email:)
  end
end
