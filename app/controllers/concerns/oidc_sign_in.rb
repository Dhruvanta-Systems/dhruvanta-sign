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

  # `identity` is what identity_from returned. Call reset_session first.
  def start_oidc_session(user, identity)
    sign_in(user)
    user.forget_me! # no remember-me cookie, and any issued before is void

    registry, token = OidcSession.open!(user:, issuer: Oidc::Config.issuer, sub: identity['sub'].to_s, sid: identity['sid'],
                                        auth_time: identity['auth_time'], acr: identity['acr'], amr: identity['amr'])
    session[:oidc_session] = token
    session[:oidc_id_token] = identity['id_token']
    Rails.logger.info("Oidc sign-in user=#{user.id} session=#{registry.id}")
  end
end
