# frozen_string_literal: true

# An operator's accept step. Off unless TERMS_VERSION is set; then a signed-in person ticks one
# box before anything that uploads, creates or sends, and again when the version changes.
# Signers without an account are never asked.
#
#   TERMS_VERSION      the version in force, for example a date; empty = no accept step
#   TERMS_TEXT         the sentence beside the box (default "I accept the terms of use.")
#   TERMS_URL          https address of the terms (required with TERMS_VERSION)
#   TERMS_PRIVACY_URL  https address of a privacy notice (optional)
module TermsOfUse
  ERROR_CODE = 'terms_acceptance_required'

  ConfigurationError = Class.new(StandardError)

  module_function

  # Nobody can be asked to accept terms they cannot open.
  def verify!
    return if version.nil? || url

    raise ConfigurationError, 'TERMS_VERSION is set, so TERMS_URL must be the https address of the terms.'
  end

  def version
    ENV['TERMS_VERSION'].to_s.strip.presence
  end

  def text
    ENV['TERMS_TEXT'].to_s.squish.presence
  end

  def url
    OperatorNotice.https_url(ENV.fetch('TERMS_URL', nil))
  end

  def privacy_url
    OperatorNotice.https_url(ENV.fetch('TERMS_PRIVACY_URL', nil))
  end

  def pending?(user)
    version.present? && user.present? && !accepted?(user)
  end

  def accepted?(user)
    TermsAcceptance.exists?(user_id: acceptors(user), version:)
  end

  def accept!(user)
    TermsAcceptance.create_or_find_by!(user_id: user.id, version:) { |record| record.accepted_at = Time.current }
  end

  # The user of a test mode account is nobody's sign-in (its API token belongs to the people of
  # the live account), so an acceptance by any of them covers it.
  def acceptors(user)
    return user.id unless user.account.testing?

    User.active.where(account_id: [user.account_id, user.account.linked_account_account.account_id]).select(:id)
  end
end
