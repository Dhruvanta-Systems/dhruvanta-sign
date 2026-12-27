# frozen_string_literal: true

require 'rails_helper'

# The window for adding the people who sign, opened from a template in a browser.
RSpec.describe 'Add recipients' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }

  before { sign_in user }

  it 'opens, without the upload list where no plan includes it' do
    get "/templates/#{template.id}/submissions/new"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="email"', 'id="phone"', 'id="detailed"')
    expect(response.body).not_to include('id="list"')
  end

  it 'opens for signing yourself' do
    get "/templates/#{template.id}/submissions/new", params: { selfsign: true }

    expect(response).to have_http_status(:ok)
  end
end
