# frozen_string_literal: true

require 'rails_helper'

describe 'Teammate invitations with AUTH_MODE=external', :oidc do
  include ActiveSupport::Testing::TimeHelpers

  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }

  def routable?(verb, path)
    Rails.application.routes.recognize_path(path, method: verb)
    true
  rescue ActionController::RoutingError
    false
  end

  describe 'stock mode' do
    it 'has no invitation routes: users are created by the existing form' do
      expect(routable?(:post, '/account_invitations')).to be(false)
      expect(routable?(:post, '/users')).to be(true)
    end
  end

  context 'with external sign-in' do
    around { |example| with_routes_for(oidc_env('AUTH_MODE' => 'external')) { example.run } }

    it 'draws no password, reset or user-creation route, only invitations' do
      expect(routable?(:post, '/users')).to be(false)
      expect(routable?(:get, '/users/new')).to be(false)
      expect(routable?(:post, '/sign_in')).to be(false)
      expect(routable?(:post, '/password')).to be(false)
      expect(routable?(:get, '/invitation')).to be(false)
      expect(routable?(:post, '/account_invitations')).to be(true)
      expect(Extensions::HostedBoot.local_auth_routes(Rails.application.routes.routes)).to be_empty
    end

    it 'lets an admin invite an email with a role and mails the invitee' do
      sign_in_via_oidc(admin)

      allow(UserMailer).to receive(:account_invitation_email).and_call_original

      expect { post '/account_invitations', params: { account_invitation: { email: 'Mate@Example.test', role: 'viewer' } } }
        .to change(AccountInvitation, :count).by(1)

      invitation = AccountInvitation.last
      expect(invitation).to have_attributes(account_id: account.id, email: 'mate@example.test', role: 'viewer',
                                            invited_by_user_id: admin.id)
      expect(UserMailer).to have_received(:account_invitation_email).with(invitation)
      expect(response).to redirect_to(settings_users_path)
    end

    it 'sends the invitee a mail that tells them to sign in with that address' do
      invitation = AccountInvitation.invite!(account:, email: 'mate@example.test', role: 'viewer')

      mail = UserMailer.account_invitation_email(invitation)

      expect(mail.to).to eq(['mate@example.test'])
      expect(mail.body.encoded).to include('/auth/oidc/start').and include('mate@example.test')
    end

    it 'shows the invite form and the pending list to an admin' do
      AccountInvitation.invite!(account:, email: 'pending@example.test', role: 'editor')
      sign_in_via_oidc(admin)

      get new_account_invitation_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('account_invitation[email]')

      get settings_users_path
      expect(response.body).to include('pending@example.test')
      expect(response.body).not_to include('/users/new')
    end

    it 'refuses people who cannot manage users' do
      sign_in_via_oidc(create(:user, account:, role: 'viewer'))

      expect { post '/account_invitations', params: { account_invitation: { email: 'x@example.test', role: 'admin' } } }
        .not_to change(AccountInvitation, :count)
    end

    it 'does not invite into another account: a removal only touches the own account' do
      other = AccountInvitation.invite!(account: create(:account), email: 'other@example.test', role: 'editor')
      sign_in_via_oidc(admin)

      expect { delete "/account_invitations/#{other.id}" }.to raise_error(ActiveRecord::RecordNotFound)
      expect(AccountInvitation.exists?(other.id)).to be(true)
    end

    it 'lets an admin withdraw an invitation' do
      invitation = AccountInvitation.invite!(account:, email: 'gone@example.test', role: 'editor')
      sign_in_via_oidc(admin)

      expect { delete "/account_invitations/#{invitation.id}" }.to change(AccountInvitation, :count).by(-1)
    end

    it 'refuses a malformed email or role' do
      sign_in_via_oidc(admin)

      expect { post '/account_invitations', params: { account_invitation: { email: 'nope', role: 'admin' } } }
        .not_to change(AccountInvitation, :count)
      expect { post '/account_invitations', params: { account_invitation: { email: 'a@example.test', role: 'root' } } }
        .not_to change(AccountInvitation, :count)
    end

    it 'refuses to invite when the plan has no room for another user' do
      Extensions.register(:plan, Fakes::PlanProvider.new(default: { plan: 'free', status: 'active', features: [],
                                                                    limits: { users: 1 } }))
      sign_in_via_oidc(admin)

      expect { post '/account_invitations', params: { account_invitation: { email: 'a@example.test', role: 'admin' } } }
        .not_to change(AccountInvitation, :count)
      expect(flash[:alert]).to match(/plan limit/i)
    end

    context 'when the invited person signs in', :oidc do
      let(:account) { create(:account, name: 'Inviting Co') }

      def user_for(email)
        User.find_by(email:)
      end

      it 'creates nothing and shows the invitation until they choose' do
        AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        accounts = Account.count

        oidc_sign_in

        expect(response).to redirect_to(pending_invitations_path)
        expect(user_for('ada@example.com')).to be_nil
        expect(Account.count).to eq(accounts)

        get pending_invitations_path
        expect(response.body).to include('Inviting Co').and include('Accept').and include('Decline')
      end

      it 'creates the user directly in the inviting account, bound to the identity, only after accept' do
        invitation = AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        oidc_sign_in
        accounts = Account.count

        post accept_pending_invitation_path(invitation)

        expect(user_for('ada@example.com')).to have_attributes(account_id: account.id, role: 'viewer',
                                                               sso_subject: fake_provider.subject,
                                                               sso_issuer: FakeOidcProvider::ISSUER)
        expect(Account.count).to eq(accounts)
        expect(AccountInvitation.pending).to be_empty

        get '/'
        expect(response.body).to include('Sign out')
      end

      it 'creates their own account when they decline the last invitation and sign-up is open' do
        invitation = AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        oidc_sign_in

        post decline_pending_invitation_path(invitation)

        expect(user_for('ada@example.com').account_id).not_to eq(account.id)
        expect(AccountInvitation.exists?(invitation.id)).to be(false)
      end

      it 'refuses cleanly, and creates nothing, when they decline and sign-up is closed' do
        invitation = AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')

        with_env('OIDC_ALLOW_SIGNUP' => 'false') do
          oidc_sign_in
          expect(response).to redirect_to(pending_invitations_path)

          post decline_pending_invitation_path(invitation)
        end

        expect(response).to have_http_status(:forbidden)
        expect(user_for('ada@example.com')).to be_nil
      end

      it 'does not show or accept an invitation for another address' do
        other_account = create(:account, name: 'Other Co')
        AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        foreign = AccountInvitation.invite!(account: other_account, email: 'someone.else@example.com', role: 'admin')
        oidc_sign_in

        get pending_invitations_path
        expect(response.body).not_to include('Other Co')
        expect { post accept_pending_invitation_path(foreign) }.to raise_error(ActiveRecord::RecordNotFound)
        expect(user_for('ada@example.com')).to be_nil
      end

      it 'does not use a held sign-in after it has expired' do
        invitation = AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        oidc_sign_in

        travel_to(20.minutes.from_now) { post accept_pending_invitation_path(invitation) }

        expect(response).to redirect_to(%r{/auth/oidc/start})
        expect(user_for('ada@example.com')).to be_nil
      end

      it 'refuses a replayed held sign-in once a user exists for that identity' do
        invitation = AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        oidc_sign_in
        create(:user, email: 'ada.later@example.com', sso_issuer: FakeOidcProvider::ISSUER, sso_subject: fake_provider.subject)

        post decline_pending_invitation_path(invitation)
        expect(response).to redirect_to(%r{/auth/oidc/start})

        post accept_pending_invitation_path(invitation)
        expect(response).to redirect_to(%r{/auth/oidc/start})
        expect(User.where(sso_subject: fake_provider.subject).count).to eq(1)
        expect(AccountInvitation.exists?(invitation.id)).to be(true)
      end

      it 'keeps account A\'s invitation when account B invites the same address' do
        mine = AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        AccountInvitation.invite!(account: create(:account), email: 'ada@example.com', role: 'editor')

        expect(AccountInvitation.exists?(mine.id)).to be(true)
        expect(AccountInvitation.pending.where(email: 'ada@example.com').count).to eq(2)
      end

      it 'does not hold or join when the provider does not assert a verified email' do
        AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'viewer')
        fake_provider.claims = { email_verified: false }

        oidc_sign_in

        expect(response).to have_http_status(:forbidden)
        expect(AccountInvitation.pending.count).to eq(1)
        expect(User.where(email: 'ada@example.com')).to be_empty
      end

      context 'with a person who already has an account' do
        let(:own) { create(:account, name: 'Own Co') }
        let!(:invitation) { AccountInvitation.invite!(account:, email: 'ada@example.com', role: 'editor') }
        let!(:ada) do
          create(:user, account: own, email: 'ada@example.com', sso_issuer: FakeOidcProvider::ISSUER,
                        sso_subject: fake_provider.subject)
        end

        it 'moves them on accept, deletes the empty account and revokes their tokens' do
          AccessToken.create!(user: ada)
          McpToken.create!(user: ada, name: 'integration')

          oidc_sign_in
          expect(response).to redirect_to(pending_invitations_path)
          post accept_pending_invitation_path(invitation)

          expect(ada.reload).to have_attributes(account_id: account.id, role: 'editor')
          expect(Account.exists?(own.id)).to be(false)
          expect(AccessToken.where(user_id: ada.id)).to be_empty
          expect(McpToken.where(user_id: ada.id)).to be_empty
        end

        it 'refuses to move them out of an account that has documents' do
          create(:template, account: own, author: ada)

          oidc_sign_in
          post accept_pending_invitation_path(invitation)

          expect(ada.reload.account_id).to eq(own.id)
          expect(flash[:alert]).to match(/documents or settings/)
          expect(AccountInvitation.pending.count).to eq(1)
        end

        it 'refuses to move them out of an account with other members' do
          create(:user, account: own)

          oidc_sign_in
          post accept_pending_invitation_path(invitation)

          expect(ada.reload.account_id).to eq(own.id)
        end

        it 'leaves them where they are when they decline' do
          oidc_sign_in
          post decline_pending_invitation_path(invitation)

          expect(ada.reload.account_id).to eq(own.id)
          expect(AccountInvitation.exists?(invitation.id)).to be(false)
        end
      end

      it 'does not match invitations on the stored address: a changed stored email cannot accept' do
        invitation = AccountInvitation.invite!(account:, email: 'victim@example.com', role: 'admin')
        attacker = create(:user, account: create(:account), email: 'attacker@example.com',
                                 sso_issuer: FakeOidcProvider::ISSUER, sso_subject: fake_provider.subject)
        attacker.update_column(:email, 'victim@example.com')
        fake_provider.claims = { email: 'attacker@example.com' }

        oidc_sign_in
        expect(response).to redirect_to('/')

        get pending_invitations_path
        expect(response).to redirect_to(%r{/auth/oidc/start})
        expect { post accept_pending_invitation_path(invitation) }.not_to(change { attacker.reload.account_id })
        expect(AccountInvitation.pending.count).to eq(1)
      end
    end
  end
end
