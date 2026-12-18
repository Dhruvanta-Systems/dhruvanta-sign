# frozen_string_literal: true

# The invitations addressed to the person who just signed in (AUTH_MODE=external),
# matched on the email address the provider verified at that sign-in. Joining an account
# always takes an explicit accept here.
#
# Two cases share this page:
#   * a new person: their verified identity is held in the session and NOTHING has been
#     created yet. Accept creates their user directly in the inviting account; declining
#     the last invitation creates their own account when sign-up is open.
#   * a known person: they are already signed in. Accept moves them only while their
#     account is still the empty one made at first sign-in (see AccountInvitation#accept!).
class PendingInvitationsController < ApplicationController
  include OidcSignIn

  layout 'plain'

  HOLD_SECONDS = 15.minutes.to_i

  skip_before_action :authenticate_user!
  skip_authorization_check

  before_action :load_identity

  rescue_from Oidc::Error do |error|
    reset_session
    render plain: "Sign-in failed (#{error.message}).", status: error.http_status
  end

  def index
    @invitations = invitations.includes(:account, :invited_by_user)
  end

  def accept
    invitation = invitations.find(params[:id])

    notice = "You joined #{invitation.account.name}."

    if held?
      accept_held(invitation, notice)
    else
      invitation.accept!(current_user, @email)
      session.delete(:oidc_verified_email)
      redirect_to default_return_path, notice:
    end
  rescue AccountInvitation::NotAcceptable => e
    redirect_to pending_invitations_path, alert: e.message
  rescue Extensions::LimitExceeded
    redirect_to pending_invitations_path, alert: 'This account has reached its plan limit for users.'
  end

  def decline
    invitations.find(params[:id]).destroy!

    return redirect_to pending_invitations_path if invitations.exists?

    held? ? continue_without_joining : redirect_to(default_return_path, notice: 'Invitation declined.')
  end

  private

  def load_identity
    pending = session[:oidc_pending]

    if pending && Time.current.to_i - pending['at'].to_i <= HOLD_SECONDS && !known_identity?(pending['identity'])
      @held = pending
      @email = pending.dig('identity', 'email').to_s.strip.downcase
    elsif user_signed_in? && session[:oidc_verified_email].present?
      @email = session[:oidc_verified_email]
    else
      session.delete(:oidc_pending)
      redirect_to oidc_start_path
    end
  end

  # A held identity is only for a person with no user yet: once one exists (for example
  # a copied cookie replayed after the person signed in and out) the sign-in must be redone.
  def known_identity?(identity)
    User.exists?(sso_issuer: Oidc::Config.issuer, sso_subject: identity['sub'].to_s)
  end

  def held?
    @held.present?
  end

  def invitations
    AccountInvitation.pending_for(@email)
  end

  def accept_held(invitation, notice)
    identity = @held['identity']
    first_name, last_name = Oidc::Linker.split_name(identity['name'].presence || identity['given_name'], identity)
    user = invitation.accept_new!(verified_email: @email, first_name:, last_name:,
                                  sso_issuer: Oidc::Config.issuer, sso_subject: identity['sub'].to_s)

    finish_held(user, default_return_path, notice)
  end

  # The last invitation was declined: a person who has not joined anything gets their own account.
  def continue_without_joining
    identity = @held['identity']

    unless Oidc::Config.allow_signup?
      reset_session
      return render plain: 'Sign-up is closed.', status: :forbidden
    end

    finish_held(Oidc::Linker.call(identity), default_return_path, 'Invitation declined.')
  end

  def finish_held(user, path, notice)
    identity = @held['identity']

    reset_session_for_sign_in
    start_oidc_session(user, identity)

    redirect_to path, notice:
  end
end
