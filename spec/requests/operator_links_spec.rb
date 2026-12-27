# frozen_string_literal: true

require 'rails_helper'

# SUPPORT_EMAIL, DISCORD_URL, CHATGPT_URL and NEWSLETTER_URL.
RSpec.describe 'Operator links' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:names) { %w[SUPPORT_EMAIL DISCORD_URL CHATGPT_URL NEWSLETTER_URL] }

  def help_links
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css('#support_channels a').pluck('href')
  end

  before { sign_in(user) }

  it 'keeps the default links when nothing is set' do
    with_env(names.index_with(nil)) { get '/settings/profile' }

    expect(help_links).to include("mailto:#{Docuseal::SUPPORT_EMAIL}", Docuseal::DISCORD_URL, Docuseal::CHATGPT_URL)
  end

  it 'uses the operator addresses' do
    with_env('SUPPORT_EMAIL' => 'help@example.test', 'DISCORD_URL' => 'https://example.test/chat',
             'CHATGPT_URL' => 'https://example.test/ai') { get '/settings/profile' }

    expect(help_links).to include('mailto:help@example.test', 'https://example.test/chat', 'https://example.test/ai')
  end

  it 'hides a link with an empty value' do
    with_env('SUPPORT_EMAIL' => '', 'DISCORD_URL' => '', 'CHATGPT_URL' => ' ') { get '/settings/profile' }

    expect(help_links).to eq([Docuseal::GITHUB_URL])
  end

  it 'leaves the help step out of the account tour without a support address' do
    with_env('SUPPORT_EMAIL' => '') do
      expect(Docuseal.app_tour_texts(support_description: 'x', next: 'y')).to eq(next: 'y')
    end
  end

  it 'removes the newsletter page and its route with an empty address' do
    with_routes_for('NEWSLETTER_URL' => '') do
      expect { Rails.application.routes.recognize_path('/newsletter', method: :put) }
        .to raise_error(ActionController::RoutingError)
    end
  end

  it 'keeps the newsletter page when nothing is set' do
    with_routes_for('NEWSLETTER_URL' => nil) do
      expect(Rails.application.routes.recognize_path('/newsletter', method: :put)).to include(controller: 'newsletters')
    end
  end
end
