# frozen_string_literal: true

require 'rails_helper'

describe AccountInvitation do
  include ActiveSupport::Testing::TimeHelpers

  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }

  def invite(email = 'New.Person@Example.test', role: 'editor')
    described_class.invite!(account:, invited_by: admin, email:, role:)
  end

  around { |example| with_env('OIDC_ISSUER' => 'https://op.example.com') { example.run } }

  # A sign-in as the OpenID Connect client does it, after the id_token is verified.
  def provision(email:)
    Oidc::Linker.call({ 'sub' => SecureRandom.uuid, 'email' => email, 'email_verified' => true, 'name' => 'New Person' })
  end

  it 'stores the email in lower case with a role and an expiry' do
    invitation = invite

    expect(invitation).to have_attributes(email: 'new.person@example.test', role: 'editor', accepted_at: nil)
    expect(invitation.expires_at).to be_within(1.minute).of(7.days.from_now)
  end

  it 'only accepts the account roles' do
    expect(described_class.new(account:, email: 'a@example.test', role: 'integration')).not_to be_valid
    expect(described_class.new(account:, email: 'a@example.test', role: 'owner')).not_to be_valid
  end

  it 'refuses an email that already has a user' do
    create(:user, email: 'taken@example.test')

    expect { invite('taken@example.test') }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it 'keeps another account\'s pending invitation for the same email' do
    mine = invite
    theirs = described_class.invite!(account: create(:account), email: 'new.person@example.test', role: 'viewer')

    expect(described_class.exists?(mine.id)).to be(true)
    expect(described_class.exists?(theirs.id)).to be(true)
  end

  it 'replaces an earlier unused invitation for the same email' do
    first = invite
    second = invite('new.person@example.test', role: 'viewer')

    expect(described_class.where(email: 'new.person@example.test').pluck(:id, :role)).to eq([[second.id, 'viewer']])
    expect(described_class.exists?(first.id)).to be(false)
  end

  describe 'signing in with an invited address' do
    it 'is held: nothing is created for a new person' do
      invite(role: 'viewer')
      claims = { 'sub' => SecureRandom.uuid, 'email' => 'new.person@example.test', 'email_verified' => true }

      expect(Oidc::Linker.pending_invitation?(claims)).to be(true)
      expect(Account.count).to eq(1)
      expect(User.where(email: 'new.person@example.test')).to be_empty
    end

    it 'is not held for a different address, or for a known person' do
      invite

      expect(Oidc::Linker.pending_invitation?({ 'sub' => 'x', 'email' => 'someone.else@example.test' })).to be(false)
      known = provision(email: 'someone.else@example.test')
      expect(Oidc::Linker.pending_invitation?({ 'sub' => known.sso_subject, 'email' => 'new.person@example.test' })).to be(false)
    end

    it 'does not move an existing user bound to another subject' do
      create(:user, email: 'new.person@example.test')

      expect { Oidc::Linker.pending_invitation?({ 'sub' => 'x', 'email' => 'new.person@example.test' }) }
        .to raise_error(Oidc::Error)
    end
  end

  describe '#accept_new!' do
    let!(:invitation) { invite(role: 'viewer') }

    def accept(email: 'new.person@example.test', target: invitation)
      target.accept_new!(verified_email: email, first_name: 'A', last_name: 'B',
                         sso_issuer: 'https://op.example.com', sso_subject: 'sub-1')
    end

    it 'creates the user in the inviting account with the invited role, once' do
      user = accept

      expect(user).to have_attributes(account_id: account.id, role: 'viewer', sso_subject: 'sub-1')
      expect(Account.count).to eq(1)
      expect { accept }.to raise_error(described_class::NotAcceptable)
    end

    it 'refuses a different verified address and an expired invitation' do
      expect { accept(email: 'someone.else@example.test') }.to raise_error(described_class::NotAcceptable)

      travel_to(8.days.from_now) { expect { accept }.to raise_error(described_class::NotAcceptable) }
      expect(User.where(email: 'new.person@example.test')).to be_empty
    end

    it 'is refused by the users limit and stays usable' do
      admin
      Extensions.register(:plan, Fakes::PlanProvider.new(default: { plan: 'free', status: 'active', features: [],
                                                                    limits: { users: 1 } }))

      expect { accept }.to raise_error(Extensions::LimitExceeded)
      expect(described_class.pending.count).to eq(1)
    end
  end

  describe '#accept!' do
    let!(:invitation) { invite(role: 'viewer') }
    let(:invitee) { provision(email: 'new.person@example.test') }

    it 'moves the person in, deletes their empty account and revokes their tokens' do
      old_account = invitee.account
      AccessToken.create!(user: invitee)
      McpToken.create!(user: invitee, name: 'integration')

      invitation.accept!(invitee, 'new.person@example.test')

      expect(invitee.reload).to have_attributes(account_id: account.id, role: 'viewer')
      expect(Account.exists?(old_account.id)).to be(false)
      expect(AccessToken.where(user_id: invitee.id)).to be_empty
      expect(McpToken.where(user_id: invitee.id)).to be_empty
      expect { invitation.accept!(invitee, 'new.person@example.test') }.to raise_error(described_class::NotAcceptable)
    end

    it 'matches on the verified address, not the stored one' do
      invitee.update_column(:email, 'new.person@example.test')

      expect { invitation.accept!(invitee, 'attacker@example.test') }.to raise_error(described_class::NotAcceptable)
      expect(invitee.reload.account_id).not_to eq(account.id)
    end

    it 'refuses an account that has a template, a webhook, a setting or a teammate' do
      create(:user, account: invitee.account)

      expect { invitation.accept!(invitee, 'new.person@example.test') }.to raise_error(described_class::NotAcceptable)

      create(:template, account: invitee.account, author: invitee)
      expect(described_class.empty_account?(invitee.account, invitee)).to be(false)
    end

    it 'treats webhooks and account settings as non-empty' do
      expect(described_class.empty_account?(invitee.account, invitee)).to be(true)

      create(:webhook_url, account: invitee.account)
      expect(described_class.empty_account?(invitee.account, invitee)).to be(false)
    end

    it 'refuses an expired invitation' do
      invitee

      travel_to(8.days.from_now) do
        expect { invitation.accept!(invitee, 'new.person@example.test') }.to raise_error(described_class::NotAcceptable)
      end
    end
  end

  it 'honours INVITATION_TTL_DAYS' do
    with_env('INVITATION_TTL_DAYS' => '1') do
      invite

      travel_to(2.days.from_now) { expect(described_class.pending).to be_empty }
    end
  end
end
