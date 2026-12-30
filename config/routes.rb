# frozen_string_literal: true

Rails.application.routes.draw do
  mount LetterOpenerWeb::Engine, at: '/letter_opener' if Rails.env.development?

  # The job console shows every account's jobs, so it is for the operator only: it is
  # mounted only when JOBS_CONSOLE_OPERATOR_SUBJECTS lists operators (comma separated
  # identity provider subjects), and never because of a user's role in an account.
  jobs_console = Rails.env.development? || ENV['JOBS_CONSOLE_OPERATOR_SUBJECTS'].to_s.strip.present?

  if !Docuseal.multitenant? && defined?(Sidekiq::Web) && jobs_console
    # An operator whose provider session has ended (external sign-in) is refused too.
    operator = lambda do |request|
      user = request.env['warden']&.authenticate(scope: :user)

      user&.sidekiq? && (!Extensions.external_auth? || OidcSession.for_token(request.session[:oidc_session])&.user_id == user.id)
    end

    constraints(operator) do
      mount Sidekiq::Web => '/jobs'
    end
  end

  root 'dashboard#index'

  get 'up' => 'rails/health#show'
  get 'manifest' => 'pwa#manifest'

  # AUTH_MODE=external: there is no local sign-in at all. The sessions, passwords,
  # invitation, setup, two-factor and password-reset routes are NOT DRAWN (not
  # redirected), and people only sign in through the OpenID Connect provider (see
  # Oidc). `new_user_session` and `destroy_user_session` are kept as names for the
  # sign-in start and the sign-out so that the rest of the app (and Devise's own
  # "please sign in" redirect) keeps working without a local login page.
  external_auth = Extensions.external_auth?

  if external_auth
    devise_for :users, skip: :all
    get '/auth/oidc/start' => 'oidc#start', as: :new_user_session
    delete '/auth/oidc/logout' => 'oidc#destroy', as: :destroy_user_session
    get '/auth/oidc/start' => 'oidc#start', as: :oidc_start
    get '/auth/oidc/callback' => 'oidc#callback', as: :oidc_callback
    get '/auth/oidc/step_up' => 'oidc#step_up', as: :oidc_step_up
    post '/auth/oidc/backchannel-logout' => 'oidc#backchannel_logout', as: :oidc_backchannel_logout
  else
    devise_for :users, path: '/', only: %i[sessions passwords],
                       controllers: { sessions: 'sessions', passwords: 'passwords' }

    devise_scope :user do
      resource :invitation, only: %i[update] do
        get '' => :edit
      end
    end
  end

  # Audit-events export for service-to-service consumers. Auth is a service JWT,
  # not a Devise session. See Api::Admin::AuditEventsController.
  namespace :api, defaults: { format: :json } do
    namespace :admin do
      resources :audit_events, only: %i[index]
    end
  end

  namespace :api, defaults: { format: :json } do
    resource :user, only: %i[show]
    put 'identity_verification/:field_uuid', to: 'identity_verification#start'
    post 'identity_verification', to: 'identity_verification#complete'
    post 'identity_verification/callbacks/:provider', to: 'identity_verification#callback'
    resources :submitters, only: %i[index show update]
    resources :submissions, only: %i[index show create update destroy] do
      resources :documents, only: %i[index], controller: 'submission_documents'
      collection do
        resources :init, only: %i[create], controller: 'submissions'
        resources :emails, only: %i[create], controller: 'submissions', as: :submissions_emails
      end
    end
    resources :templates, only: %i[update show index destroy] do
      resources :clone, only: %i[create], controller: 'templates_clone'
      resources :submissions, only: %i[index create]
    end
    resources :tools, only: %i[] do
      post :merge, on: :collection
      post :verify, on: :collection
    end
    scope 'events' do
      resources :form_events, only: %i[index], path: 'form/:type'
      resources :submission_events, only: %i[index], path: 'submission/:type'
    end
  end

  resources :verify_pdf_signature, only: %i[create]
  resource :mfa_setup, only: %i[show new edit create destroy], controller: 'mfa_setup' unless external_auth
  resource :terms_acceptance, only: %i[show create], path: 'accept_terms'
  resources :account_configs, only: %i[create destroy]
  resources :account_custom_fields, only: %i[create]
  resources :user_configs, only: %i[create]
  resources :encrypted_user_configs, only: %i[destroy]
  resources :timestamp_server, only: %i[create] unless Docuseal.multitenant?
  resources :dashboard, only: %i[index]
  resources :analytics, only: %i[index]
  resources :search, only: %i[index]
  resources :setup, only: %i[index create] unless external_auth
  resource :newsletter, only: %i[show update] if Docuseal.newsletter_url
  # With external sign-in people are not created or invited here (and have no local
  # password to reset); they appear on first sign-in.
  resources :users, only: external_auth ? %i[edit update destroy] : %i[new create edit update destroy] do
    unless external_auth
      resource :send_reset_password, only: %i[update], controller: 'users_send_reset_password'
    end
  end
  # Teammates are invited by email and join when they accept after signing in.
  resources :account_invitations, only: %i[new create destroy] if external_auth

  if external_auth
    resources :pending_invitations, only: %i[index] do
      member do
        post :accept
        post :decline
      end
    end
  end
  resource :user_signature, only: %i[edit update destroy]
  resource :user_initials, only: %i[edit update destroy]
  resources :submissions_archived, only: %i[index], path: 'submissions/archived'
  resources :submissions, only: %i[index], controller: 'submissions_dashboard'
  resources :submissions, only: %i[show destroy] do
    resources :approval_steps, only: %i[index create update]
    resources :unarchive, only: %i[create], controller: 'submissions_unarchive'
    resources :events, only: %i[index], controller: 'submission_events'
    resources :download, only: %i[index], controller: 'submissions_download'
    resources :documents_metadata, only: %i[index], controller: 'submission_documents_metadata'
    resources :resend_email, only: %i[create], controller: 'submissions_resend_email'
    get ':tab', action: :show, on: :member, as: :tab, constraints: { tab: /recipients/ }
  end
  resources :submitters, only: %i[edit update]
  resources :console_redirect, only: %i[index]
  resources :upgrade, only: %i[index], controller: 'console_redirect'
  resources :manage, only: %i[index], controller: 'console_redirect'
  resource :testing_account, only: %i[create destroy]
  resources :testing_api_settings, only: %i[index]
  resources :submitters_autocomplete, only: %i[index]
  resources :submitters_resubmit, only: %i[update]
  resources :template_folders_autocomplete, only: %i[index]
  resources :webhook_secret, only: %i[show update]
  resources :webhook_hmac, only: %i[show]
  resources :webhook_preferences, only: %i[update]
  resource :templates_upload, only: %i[create]
  authenticated do
    resource :templates_upload, only: %i[show], path: 'new'
  end
  resources :templates_archived, only: %i[index], path: 'templates/archived'
  resources :templates_shared, only: %i[index], path: 'templates/shared'
  resources :folders, only: %i[show edit update destroy], controller: 'template_folders'
  resources :template_sharings_testing, only: %i[create]
  resources :templates, only: %i[index], controller: 'templates_dashboard'
  resources :submissions_filters, only: %i[show], param: 'name'
  resources :templates, only: %i[new create edit update show destroy] do
    resources :bulk_send, only: %i[new create], controller: 'submissions_bulk_send'
    resources :clone, only: %i[new create], controller: 'templates_clone'
    resource :debug, only: %i[show], controller: 'templates_debug' if Rails.env.development?
    resources :documents, only: %i[index create], controller: 'template_documents'
    resources :documents_modify, only: %i[create], controller: 'template_documents_modify'
    resources :documents_page_objects, only: %i[index], controller: 'template_documents_page_objects'
    resources :documents_metadata, only: %i[index], controller: 'template_documents_metadata'
    resources :documents_crop, only: %i[index create], controller: 'template_documents_crop'
    resources :clone_and_replace, only: %i[create], controller: 'templates_clone_and_replace'
    resources :detect_fields, only: %i[create], controller: 'templates_detect_fields' unless Docuseal.multitenant?
    resources :restore, only: %i[create], controller: 'templates_restore'
    resources :archived, only: %i[index], controller: 'templates_archived_submissions'
    resources :submissions, only: %i[new create]
    resource :folder, only: %i[edit update], controller: 'templates_folders'
    resource :preview, only: %i[show], controller: 'templates_preview'
    resource :form, only: %i[show], controller: 'templates_form_preview'
    resource :code_modal, only: %i[show], controller: 'templates_code_modal'
    resource :preferences, only: %i[show create destroy], controller: 'templates_preferences'
    resources :versions, only: %i[index show create], controller: 'templates_versions'
    resource :share_link, only: %i[show create], controller: 'templates_share_link'
    resource :share_link_qr, only: %i[show], controller: 'templates_share_link_qr'
    resources :recipients, only: %i[create], controller: 'templates_recipients'
    resources :prefillable_fields, only: %i[create], controller: 'templates_prefillable_fields'
    resources :submissions_export, only: %i[index new]
  end
  resources :preview_document_page, only: %i[show], path: '/preview/:signed_key'
  resource :blobs_proxy, only: %i[show], path: '/file/:signed_uuid/*filename',
                         controller: 'api/active_storage_blobs_proxy'
  resource :blobs_proxy, only: %i[show], path: '/blobs_proxy/:signed_uuid/*filename',
                         controller: 'api/active_storage_blobs_proxy'

  if !Docuseal.multitenant? || Rails.env.local?
    get '/disk/:encoded_key/*filename' => 'active_storage/disk#show', as: :rails_disk_service
  end

  scope '/embed' do
    get '/form/:slug', to: 'embed_form#show', as: :embed_form
  end
  ActiveSupport.run_load_hooks(:multitenant_routes, self) if Docuseal.multitenant?

  resources :start_form, only: %i[show update], path: 'd', param: 'slug' do
    get :completed
  end

  resource :resubmit_form, controller: 'start_form_resubmit', only: :update
  resources :start_form_self, only: :update
  resource :submit_form_email_2fa, only: %i[create update]
  resources :start_form_email_2fa_send, only: :create

  resources :submit_form, only: %i[], path: '' do
    get :success, on: :collection
  end

  resources :submit_form, only: %i[show update], path: 's', param: 'slug' do
    resources :values, only: %i[index], controller: 'submit_form_values'
    resources :download, only: %i[index], controller: 'submit_form_download'
    resources :documents, only: %i[index], controller: 'submit_form_completed_download'
    resources :decline, only: %i[create], controller: 'submit_form_decline'
    resources :delegate, only: %i[create], controller: 'submit_form_delegate'
    resources :invite, only: %i[create], controller: 'submit_form_invite'
    resources :voice_signature, only: %i[create], controller: 'submit_form_voice_signature'
    resource :video_kyc, only: %i[show create], controller: 'submit_form_video_kyc'
    resources :metadata, only: %i[index], controller: 'submit_form_metadata'
    resource :click_email, only: %i[create], controller: 'submit_form_click_email'
    resources :view, only: %i[create], controller: 'submit_form_view'
    resources :upload, only: %i[create], controller: 'submit_form_upload'
    resources :prefill_attachments, only: %i[create], controller: 'submit_form_prefill_attachments'
    resources :debug, only: %i[index], controller: 'submissions_debug' if Rails.env.development?
    get :completed
    get :delegated
  end

  resources :submit_form_draw_signature, only: %i[show], path: 'p', param: 'slug'

  resources :submissions_preview, only: %i[show], path: 'e', param: 'slug' do
    get :completed
    resources :download, only: %i[index], controller: 'submissions_preview_download'
  end

  resources :send_submission_email, only: %i[create]

  resources :submitters, only: %i[] do
    resources :download, only: %i[index], controller: 'submitters_download', constraints: { submitter_id: /\d+/ }
    resources :send_email, only: %i[create], controller: 'submitters_send_email'
  end

  resources :submitters, only: %i[], param: 'slug' do
    resources :download, only: %i[index], controller: 'submit_form_completed_download'
  end

  resources :settings, only: %i[index]

  scope '/settings', as: :settings do
    unless Docuseal.multitenant?
      # Hosted mode: storage, SMS and SMTP are the operator's (ports), not the account's.
      resources :storage, only: %i[index create], controller: 'storage_settings' unless Extensions.operator_managed_infra?
      resources :search_entries_reindex, only: %i[create] unless Extensions.operator_managed_infra?
      resources :sms, only: %i[index create], controller: 'sms_settings' unless Extensions.operator_managed_infra?
      resources :mcp, only: %i[index new create destroy], controller: 'mcp_settings'
    end
    if Docuseal.demo? || !Docuseal.multitenant?
      resources :api, only: %i[index create], controller: 'api_settings'
      resource :reveal_access_token, only: %i[show create], controller: 'reveal_access_token'
    end
    resources :email, only: %i[index create destroy], controller: 'email_smtp_settings' unless Extensions.operator_managed_infra?
    resources :sso, only: %i[index create], controller: 'sso_settings' if Extensions.saml_settings?
    resources :notifications, only: %i[index create], controller: 'notifications_settings'
    resource :esign, only: %i[show create new update destroy], controller: 'esign_settings'
    resources :users, only: %i[index]
    resources :archived_users, only: %i[index], path: 'users/:status', controller: 'users',
                               defaults: { status: :archived }
    resources :integration_users, only: %i[index], path: 'users/:status', controller: 'users',
                                  defaults: { status: :integration }
    resource :personalization, only: %i[show create], controller: 'personalization_settings'
    resources :webhooks, only: %i[index show new create update destroy], controller: 'webhook_settings' do
      post :resend

      resources :events, only: %i[show], controller: 'webhook_events' do
        post :resend, on: :member
        post :refresh, on: :member
      end
    end
    resource :account, only: Docuseal.multitenant? ? %i[show update destroy] : %i[show update]
    resources :subscriptions, only: %i[index]
    resources :profile, only: %i[index] do
      collection do
        patch :update_contact
        patch :update_password unless external_auth
        patch :update_app_url
      end
    end
  end

  match '/mcp', to: 'mcp#call', via: %i[get post]

  get '/js/:filename', to: 'embed_scripts#show', as: :embed_script

  ActiveSupport.run_load_hooks(:routes, self)
end
