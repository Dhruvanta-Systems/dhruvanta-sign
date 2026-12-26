# frozen_string_literal: true

require 'rails_helper'

# SENDER_NOTICE_* beside the send buttons, DELETE_NOTICE_* in the delete confirmation.
RSpec.describe 'Operator notices' do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:) }
  let(:template) { create(:template, account:, author: user) }
  let(:env) do
    { 'SENDER_NOTICE_TEXT' => 'You are <b>responsible</b>.', 'SENDER_NOTICE_LINK_URL' => 'https://example.test/terms',
      'SENDER_NOTICE_LINK_LABEL' => 'Rules', 'DELETE_NOTICE_TEXT' => 'Keep a copy first.',
      'DELETE_NOTICE_LINK_URL' => 'http://example.test/', 'DELETE_NOTICE_LINK_LABEL' => nil }
  end

  let(:question) do
    'template_deletion_is_irreversible_and_will_permanently_remove_all_associated_signed_documents_with_it_are_you_sure_'
  end

  before { sign_in(user) }

  def doc
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def confirmation
    doc.css('[data-turbo-confirm]').pluck('data-turbo-confirm').find { |text| text.include?('irreversible') }
  end

  it 'shows the sender notice as plain text beside the send button' do
    with_env(env) { get "/templates/#{template.id}/submissions/new" }

    notice = doc.at_css('.sender-notice')
    expect(notice.text.squish).to eq('You are <b>responsible</b>. Rules')
    expect(notice.at_css('a')['href']).to eq('https://example.test/terms')
  end

  it 'adds the delete notice to the confirmation, without a link that is not https' do
    template.update!(archived_at: Time.current)

    with_env(env) { get '/templates/archived' }

    expect(confirmation).to end_with("\n\nKeep a copy first.")
  end

  it 'shows nothing extra when unset' do
    template.update!(archived_at: Time.current)

    with_env(env.transform_values { nil }) { get '/templates/archived' }

    expect(confirmation).to eq(I18n.t(question))
  end

  it 'has no sender notice when unset' do
    with_env(env.transform_values { nil }) { get "/templates/#{template.id}/submissions/new" }

    expect(doc.at_css('.sender-notice')).to be_nil
  end
end
