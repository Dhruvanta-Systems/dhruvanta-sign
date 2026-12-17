# frozen_string_literal: true

require 'rails_helper'
require_relative '../support/safe_return_path_corpus'

describe SafeReturnPath do
  context 'with the sign-in redirect', :oidc do
    around { |example| with_routes_for(oidc_env('AUTH_MODE' => 'external')) { example.run } }

    SafeReturnPathCorpus::REFUSED.compact.compact_blank.each do |value|
      it "sends the person to the root instead of #{value.inspect}" do
        get oidc_authorize(return_to: value)

        expect(response).to redirect_to('/')
      end
    end

    it 'sends the person to an accepted local path' do
      get oidc_authorize(return_to: '/templates/1?x=1')

      expect(response).to redirect_to('/templates/1?x=1')
    end
  end
end
