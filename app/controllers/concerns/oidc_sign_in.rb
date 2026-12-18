# frozen_string_literal: true

# Starts the signed-in session for a person who authenticated through the OpenID
# Connect provider (shared by the callback and by the invitation page, where a sign-in
# can finish only after the person has chosen).
module OidcSignIn
  extend ActiveSupport::Concern

  IDENTITY_KEYS = %w[sub email name given_name family_name sid auth_time acr amr].freeze

  private

  # The verified facts of a sign-in that are kept while the person decides.
  def identity_from(claims, id_token)
    claims.to_h.slice(*IDENTITY_KEYS).merge('id_token' => id_token)
  end

  # Ends whatever this browser was signed in as and starts a new session (a new session
  # id, nothing carried over). Use it, not a bare reset_session, before a sign-in:
  # reset_session empties the session but not the user Warden already loaded for this
  # request, so a later sign_in of that same user would be skipped as "already signed
  # in" and the new session would hold no user at all.
  def reset_session_for_sign_in
    sign_out(:user)
    reset_session
  end

  # Where a person goes after signing in when no return path was asked for
  # (OIDC_DEFAULT_RETURN_PATH, default this app's root).
  def default_return_path
    Oidc::Config.default_return_path || root_path
  end

  # `identity` is what identity_from returned. Call reset_session_for_sign_in first.
  def start_oidc_session(user, identity)
    # force: a completed sign-in always writes the user into the new session, even when
    # Warden still remembers that user from the cookie this request arrived with.
    sign_in(user, force: true)
    user.forget_me! # no remember-me cookie, and any issued before is void

    registry, token = OidcSession.open!(user:, issuer: Oidc::Config.issuer, sub: identity['sub'].to_s, sid: identity['sid'],
                                        auth_time: identity['auth_time'], acr: identity['acr'], amr: identity['amr'])
    session[:oidc_session] = token
    session[:oidc_id_token] = identity['id_token']
    Rails.logger.info("Oidc sign-in user=#{user.id} session=#{registry.id}")
  end
end
