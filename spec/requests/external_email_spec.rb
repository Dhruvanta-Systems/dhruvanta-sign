# frozen_string_literal: true

require 'rails_helper'

# With AUTH_MODE=external the email address belongs to the identity provider: a person
# cannot change it from the app, so it cannot be pointed at someone else's address.
describe 'Email address with external sign-in', :oidc do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:, email: 'ada@example.com') }

  around { |example| with_routes_for(oidc_env('AUTH_MODE' => 'external')) { example.run } }

  before { sign_in_via_oidc(user) }

  it 'ignores an email in the profile update' do
    patch '/settings/profile/update_contact', params: { user: { first_name: 'Ada2', email: 'victim@example.com' } }

    expect(user.reload).to have_attributes(email: 'ada@example.com', first_name: 'Ada2')
  end

  it 'ignores an email in the user update, for oneself and for a teammate' do
    mate = create(:user, account:, email: 'mate@example.com')

    patch "/users/#{user.id}", params: { user: { email: 'victim@example.com' } }
    patch "/users/#{mate.id}", params: { user: { email: 'victim2@example.com' } }

    expect(user.reload.email).to eq('ada@example.com')
    expect(mate.reload.email).to eq('mate@example.com')
  end

  it 'lets the person who owns the address still sign in after an attempt to take it' do
    patch '/settings/profile/update_contact', params: { user: { email: 'victim@example.com' } }

    fake_provider.subject = SecureRandom.uuid
    fake_provider.claims = { email: 'victim@example.com' }
    oidc_sign_in

    expect(User.find_by!(sso_subject: fake_provider.subject).email).to eq('victim@example.com')
    expect(response).to redirect_to('/')
  end
end
