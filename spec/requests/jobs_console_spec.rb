# frozen_string_literal: true

require 'rails_helper'
require 'sidekiq/web'

describe 'Job console' do
  let(:issuer) { 'https://op.example.com' }
  let(:admin) { create(:user, email: 'admin@example.test', sso_issuer: issuer, sso_subject: 'admin-sub') }
  let(:operator) { create(:user, email: 'ops@example.test', sso_issuer: issuer, sso_subject: 'op-sub') }
  let(:env) { { 'OIDC_ISSUER' => issuer, 'JOBS_CONSOLE_OPERATOR_SUBJECTS' => ' op-sub, other-sub' } }

  context 'without an operator list' do
    it 'is not mounted' do
      sign_in(admin)

      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
    end
  end

  context 'with an operator list' do
    around { |example| with_routes_for(env) { example.run } }

    it 'has no route for an account admin who is not an operator' do
      sign_in(admin)

      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
    end

    it 'has no route for a user whose email matches but whose subject is not listed' do
      sign_in(create(:user, email: 'op-sub@example.test', sso_subject: 'someone-else', sso_issuer: issuer))

      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
    end

    it 'has no route for a listed subject from another issuer' do
      sign_in(create(:user, sso_issuer: 'https://other.example.com', sso_subject: 'op-sub'))

      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
    end

    it 'has no route when nobody is signed in' do
      expect { get '/jobs' }.to raise_error(ActionController::RoutingError)
    end

    it 'serves the console to an operator' do
      allow(Sidekiq::Web).to receive(:call).and_return([200, { 'content-type' => 'text/plain' }, ['console']])
      sign_in(operator)

      get '/jobs'

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq('console')
    end
  end
end
