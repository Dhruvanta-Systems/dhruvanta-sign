# frozen_string_literal: true

require 'rails_helper'
require 'sidekiq/web'

# With AUTH_MODE=external the provider's session is the only session: ending it ends
# access through the browser cookie, the JSON API and (for a person-level logout) tokens.
describe 'Ending an external sign-in', :oidc do
  let(:fake) { fake_provider }
  let(:user) { create(:user, email: 'ada@example.com') }

  around { |example| with_routes_for(oidc_env('AUTH_MODE' => 'external')) { example.run } }

  def back_channel_logout(**claims)
    post '/auth/oidc/backchannel-logout', params: { logout_token: fake.logout_token(**claims) }
  end

  describe 'the JSON API with the browser cookie' do
    it 'answers 401 once the registry row is revoked' do
      sign_in_via_oidc(user)

      get '/api/templates'
      expect(response).to have_http_status(:ok)

      user.oidc_sessions.sole.revoke!

      get '/api/templates'
      expect(response).to have_http_status(:unauthorized)
    end

    it 'answers 401 once the registry row has expired' do
      sign_in_via_oidc(user)
      user.oidc_sessions.sole.update!(expires_at: 1.minute.ago)

      get '/api/templates'

      expect(response).to have_http_status(:unauthorized)
    end

    it 'answers 401 for a revoked cookie with no token' do
      sign_in_via_oidc(user)
      user.oidc_sessions.sole.revoke!

      get '/api/templates'

      expect(response).to have_http_status(:unauthorized)
    end

    it 'judges a call with a token by the token alone: a revoked cookie does not matter' do
      sign_in_via_oidc(user)
      token = AccessToken.create!(user:).token
      user.oidc_sessions.sole.revoke!

      get '/api/templates', headers: { 'X-Auth-Token' => token }

      expect(response).to have_http_status(:ok)
    end

    it 'does not let a valid cookie rescue an invalid token' do
      sign_in_via_oidc(user)

      get '/api/templates', headers: { 'X-Auth-Token' => 'not-a-token' }

      expect(response).to have_http_status(:unauthorized)
    end

    it 'does not touch a call that carries an API token' do
      token = AccessToken.create!(user:).token

      get '/api/templates', headers: { 'X-Auth-Token' => token }

      expect(response).to have_http_status(:ok)
    end
  end

  describe 'the job console' do
    around do |example|
      with_routes_for(oidc_env('AUTH_MODE' => 'external', 'JOBS_CONSOLE_OPERATOR_SUBJECTS' => 'placeholder')) { example.run }
    end

    it 'is served to an operator with an active session and refused once the session row is revoked' do
      allow(Sidekiq::Web).to receive(:call).and_return([200, { 'content-type' => 'text/plain' }, ['console']])
      sign_in_via_oidc(user)

      with_env('JOBS_CONSOLE_OPERATOR_SUBJECTS' => user.reload.sso_subject) do
        get '/jobs'
        expect(response).to have_http_status(:ok)

        user.oidc_sessions.sole.revoke!

        expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
      end
    end
  end

  describe 'the remember-me cookie' do
    it 'is not issued, and one issued earlier is voided' do
      user.update!(remember_created_at: 1.day.ago)

      sign_in_via_oidc(user)

      expect(response.headers['Set-Cookie'].to_s).not_to include('remember_user_token')
      expect(cookies['remember_user_token']).to be_blank
      expect(user.reload.remember_created_at).to be_nil
    end
  end

  describe 'a back-channel logout' do
    it 'revokes the API and MCP tokens when it names the person only' do
      sign_in_via_oidc(user)
      token = AccessToken.create!(user:).token
      McpToken.create!(user:, name: 'integration')
      subject_id = user.reload.sso_subject

      back_channel_logout(sub: subject_id, sid: nil)

      expect(response).to have_http_status(:ok)
      reset! # a token client holds no browser cookie
      get '/api/templates', headers: { 'X-Auth-Token' => token }
      expect(response).to have_http_status(:unauthorized)
      expect(McpToken.where(user_id: user.id)).to be_empty
    end

    it 'leaves tokens alone when it ends one provider session' do
      sign_in_via_oidc(user)
      token = AccessToken.create!(user:).token

      back_channel_logout(sub: user.reload.sso_subject, sid: 'sid-1')

      reset! # a token client holds no browser cookie
      get '/api/templates', headers: { 'X-Auth-Token' => token }
      expect(response).to have_http_status(:ok)
    end
  end
end
