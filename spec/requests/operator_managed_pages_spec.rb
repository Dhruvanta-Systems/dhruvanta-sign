# frozen_string_literal: true

require 'rails_helper'

# An installation whose operator manages the infrastructure, with external sign-in: several
# settings routes are not drawn, so a page naming one of them is a server error. Every main
# signed-in page is opened with those switches on and the routes redrawn.
RSpec.describe 'Signed-in pages with operator managed infrastructure', :oidc do
  let(:account) { create(:account) }
  let(:user) { create(:user, account:, role: 'admin') }
  let(:template) { create(:template, account:, author: user) }
  let(:two_signers) { create(:template, account:, author: user, submitter_count: 2) }
  let(:submission) do
    create(:submission, :with_submitters, template: two_signers, created_by_user: user).tap do |record|
      record.submitters.last.update!(phone: '+15555550100')
    end
  end

  around do |example|
    env = oidc_env('AUTH_MODE' => 'external', 'HOSTED_MODE' => 'false',
                   'SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS' => 'true', 'HIDE_SETTINGS' => 'account,plans,test_mode',
                   'ABUSE_CONTROLS' => 'true', 'ASCII_DOWNLOAD_NAMES' => 'true')

    with_routes_for(env) { example.run }
  end

  before { sign_in_via_oidc(user) }

  # A link to an address that only answers another verb opens an error page.
  def broken_links
    links = Nokogiri::HTML(response.body).css('a[href^="/"]').pluck('href').uniq

    links.reject do |href|
      path = href.split(/[?#]/).first.to_s

      path.blank? || path.start_with?('//', '/file/', '/blobs_proxy/', '/new') ||
        Rails.application.routes.recognize_path(path, method: :get)
    rescue ActionController::RoutingError
      false
    end
  end

  def expect_page_to_open(path, params = {})
    get path, params: params

    expect(response).to have_http_status(:ok), "#{path} #{params} answered #{response.status} #{response.location}"
    expect(broken_links).to be_empty, "#{path} links to #{broken_links}" if response.media_type == 'text/html'
  end

  it 'runs without the routes this installation does not draw' do
    helpers = Rails.application.routes.url_helpers

    %i[settings_sms_path settings_email_index_path settings_storage_index_path settings_sso_index_path
       new_user_path].each { |name| expect(helpers).not_to respond_to(name) }
  end

  it 'opens the add recipients window in every form' do
    path = "/templates/#{template.id}/submissions/new"

    expect_page_to_open path
    expect_page_to_open path, selfsign: true
    expect_page_to_open path, with_link: true
    expect_page_to_open "/templates/#{two_signers.id}/submissions/new"
    expect_page_to_open "/templates/#{two_signers.id}/submissions/new", selfsign: true

    template.update!(preferences: template.preferences.merge('require_phone_2fa' => true))
    expect_page_to_open path

    template.fields.first['prefillable'] = true
    template.update!(preferences: {}, fields: template.fields)
    expect_page_to_open path
  end

  it 'sends the bulk list to the plans page without a plan that has it' do
    get "/templates/#{template.id}/bulk_send/new"

    expect(response).to redirect_to('/settings/subscriptions')
  end

  it 'opens the template pages' do
    base = "/templates/#{template.id}"

    ['', '/edit', '/preferences', '/share_link', '/share_link_qr', '/clone/new', '/folder/edit', '/code_modal',
     '/preview', '/form', '/archived', '/submissions_export/new'].each { |page| expect_page_to_open "#{base}#{page}" }

    expect_page_to_open "/folders/#{template.folder_id}"
    expect_page_to_open "#{base}/submissions_export", format: 'csv'
  end

  it 'opens the document pages and lists' do
    expect_page_to_open "/submissions/#{submission.id}"
    expect_page_to_open "/submitters/#{submission.submitters.first.id}/edit"
    expect_page_to_open "/submitters/#{submission.submitters.last.id}/edit"
    expect_page_to_open "/submissions/#{submission.id}/events"

    ['/', '/templates', '/submissions', '/submissions/archived', '/templates/archived', '/templates/shared',
     '/search?q=a'].each { |path| expect_page_to_open path }
  end

  it 'answers a resend with a redirect' do
    post "/submitters/#{submission.submitters.first.id}/send_email"
    expect(response).to have_http_status(:redirect)

    post "/submissions/#{submission.id}/resend_email"
    expect(response).to redirect_to('/')
  end

  it 'opens the settings, users and invitation pages' do
    AccountInvitation.invite!(account:, invited_by: user, email: 'teammate@example.com', role: 'editor')

    ['/settings', '/settings/profile', '/settings/account', '/settings/notifications', '/settings/personalization',
     '/settings/users', '/settings/users/archived', '/settings/api', '/settings/webhooks', '/settings/mcp',
     '/settings/esign', '/settings/subscriptions', '/settings/reveal_access_token',
     "/users/#{user.id}/edit", '/account_invitations/new', '/user_signature/edit',
     '/user_initials/edit'].each { |path| expect_page_to_open path }

    get '/testing_api_settings' # only for a test mode account
    expect(response).to redirect_to('/')

    get '/pending_invitations'
    expect(response).to redirect_to('/auth/oidc/start')

    get '/analytics'
    expect(response).to redirect_to('/settings/subscriptions')
  end

  it 'adds a recipient from the e-mail tab and opens the next page' do
    expect do
      post "/templates/#{template.id}/submissions", params: { emails: 'invited@example.com', send_email: '1' }
    end.to change(Submission, :count).by(1)

    expect(response).to redirect_to("/templates/#{template.id}")

    expect_page_to_open "/templates/#{template.id}"
    expect(response.body).to include('invited@example.com')
  end

  def open_window
    get "/templates/#{template.id}/submissions/new"

    Nokogiri::HTML(response.body)
  end

  def add_by_phone
    submitters = [{ uuid: template.submitters.first['uuid'], phone: '+15555550123' }]

    post "/templates/#{template.id}/submissions", params: { submission: { '1' => { submitters: } } }
  end

  def update_and_ask_for_a_text_message
    patch "/submitters/#{submission.submitters.last.id}",
          params: { submitter: { phone: '+15555550101' }, send_sms: '1' }
  end

  context 'without a way to send text messages or a plan with bulk sending' do
    it 'adds a person by phone and says before and after that nothing is sent' do
      window = open_window

      expect(window.at_css('#phone').text).to include(I18n.t('no_text_message_will_be_sent_copy_the_link'))
      expect(window.at_css('#phone button').text).to include(I18n.t('add_recipients'))
      expect(window.at_css('#phone toggle-on-checked')).to be_nil

      add_by_phone

      expect(flash[:notice]).to eq([I18n.t('new_recipients_have_been_added'),
                                    I18n.t('no_text_message_was_sent_copy_the_link')].join(' '))
      expect(Submitter.last.sent_at).to be_nil

      expect_page_to_open "/submissions/#{Submitter.last.submission_id}"
      expect(response.body).to include("/s/#{Submitter.last.slug}", I18n.t('copy_link'))
      expect(response.body).not_to include(I18n.t('send_sms'))
    end

    it 'does not offer the upload list' do
      expect(open_window.at_css('#list, #option_list')).to be_nil
    end

    it 'saves a recipient when a text message is asked for' do
      update_and_ask_for_a_text_message

      expect(response).to have_http_status(:redirect)
      expect(flash[:notice]).to eq(I18n.t('changes_have_been_saved'))
    end
  end

  context 'with a text message sender and a plan with bulk sending' do
    let(:sms_job) { class_double(Class.new { def self.perform_async(*); end }, perform_async: nil) }
    let(:plan) do
      answer = { plan: 'pro', status: 'active', features: ['bulk_send'], limits: {}, suspended: false }

      Class.new { define_method(:account_plan) { |_| answer } }.new
    end

    before do
      stub_const('SendSubmitterInvitationSmsJob', sms_job)
      Extensions.register(:plan, plan)
    end

    it 'offers the phone send button and the upload list as before' do
      window = open_window

      expect(window.at_css('#phone toggle-on-checked')).to be_present
      expect(window.at_css('#phone').text).not_to include(I18n.t('no_text_message_will_be_sent_copy_the_link'))
      expect(window.at_css('#list')).to be_present
      expect(window.at_css('#option_list')).to be_present
    end

    it 'adds a person by phone without the notice' do
      add_by_phone

      expect(flash[:notice]).to eq(I18n.t('new_recipients_have_been_added'))
    end

    it 'offers to send a text message' do
      expect_page_to_open "/submissions/#{submission.id}"

      expect(response.body).to include(I18n.t('send_sms'))
    end

    it 'queues a text message when one is asked for' do
      update_and_ask_for_a_text_message

      expect(sms_job).to have_received(:perform_async)
    end
  end
end
