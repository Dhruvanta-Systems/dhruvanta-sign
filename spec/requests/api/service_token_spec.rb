# frozen_string_literal: true

require 'rails_helper'

# /api accepts `Authorization: Bearer <JWT>` from another service when it is configured:
# the subject maps to one non-admin user of one account (SERVICE_JWT_API_CLIENTS).
describe 'API with a service bearer token' do
  let(:issuer) { 'https://issuer.example.test' }
  let(:account) { create(:account) }
  let!(:editor) { create(:user, account:, role: 'editor', email: 'machine@example.test') }
  let!(:template) { create(:template, account:, author: editor) }
  let(:clients) { "svc-client-1=#{account.id}:machine@example.test" }
  let(:ec_key) { OpenSSL::PKey::EC.generate('prime256v1') }
  let(:kid) { SecureRandom.uuid }
  let(:jwk) { JWT::JWK.new(ec_key, kid:, alg: 'ES256', use: 'sig') }
  let(:env) do
    { 'SERVICE_JWT_JWKS_URL' => jwks_url, 'SERVICE_JWT_AUDIENCE' => audience, 'SERVICE_JWT_ISSUER' => issuer,
      'SERVICE_JWT_API_CLIENTS' => clients, 'SERVICE_JWT_API_READ_SCOPE' => read_scope,
      'SERVICE_JWT_API_WRITE_SCOPE' => write_scope, 'SERVICE_JWT_API_DELETE_SCOPE' => delete_scope }
  end

  around { |example| with_env(env) { example.run } }

  def jwks_url = 'http://localhost:8081/.well-known/jwks.json'
  def audience = 'api.example.test'
  def read_scope = 'svc:api.read'
  def write_scope = 'svc:api.write'
  def delete_scope = 'svc:api.delete'

  before do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

    stub_request(:get, jwks_url).to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                                           body: { keys: [jwk.export] }.to_json)
  end

  def mint(signing_key: ec_key, **overrides)
    now = Time.now.utc.to_i
    claims = { iss: issuer, sub: 'svc-client-1', aud: audience, scopes: read_scope, iat: now, exp: now + 60,
               jti: SecureRandom.uuid }.merge(overrides)

    JWT.encode(claims, signing_key, 'ES256', { kid:, typ: 'JWT' })
  end

  def bearer(token)
    { 'Authorization' => "Bearer #{token}" }
  end

  it 'lets a read token GET but not POST' do
    get '/api/templates', headers: bearer(mint)
    expect(response).to have_http_status(:ok)

    post "/api/templates/#{template.id}/clone", headers: bearer(mint)
    expect(response).to have_http_status(:forbidden)
  end

  it 'lets a write token create a submission, which a read token can then fetch' do
    post '/api/submissions', headers: bearer(mint(scopes: write_scope)), params: {
      template_id: template.id, send_email: false, submitters: [{ role: 'First Party', email: 'signer@example.test' }]
    }.to_json
    expect(response).to have_http_status(:ok)

    submission = Submission.order(:id).last
    expect(submission.created_by_user_id).to eq(editor.id)

    get "/api/submissions/#{submission.id}", headers: bearer(mint)
    expect(response).to have_http_status(:ok)
  end

  describe 'deleting submissions' do
    let(:own) { create(:submission, :with_submitters, template:, created_by_user: editor) }
    let(:colleague) { create(:user, account:, role: 'editor') }
    let(:foreign) { create(:submission, :with_submitters, template:, created_by_user: colleague) }
    let(:deleter) { mint(scopes: delete_scope) }

    it 'permanently deletes a submission created by its own user' do
      delete "/api/submissions/#{own.id}?permanently=true", headers: bearer(deleter)

      expect(response).to have_http_status(:ok)
      expect(Submission.exists?(own.id)).to be(false)
    end

    it 'archives a submission created by its own user when not permanent' do
      delete "/api/submissions/#{own.id}", headers: bearer(deleter)

      expect(response).to have_http_status(:ok)
      expect(own.reload.archived_at).to be_present
    end

    it 'answers 404 for another user\'s submission, which stays' do
      delete "/api/submissions/#{foreign.id}?permanently=true", headers: bearer(deleter)

      expect(response).to have_http_status(:not_found)
      expect(Submission.exists?(foreign.id)).to be(true)
    end

    it 'answers 404 for a submission of another account' do
      other_user = create(:user)
      other = create(:submission, :with_submitters, template: create(:template, account: other_user.account, author: other_user),
                                                    created_by_user: other_user)

      delete "/api/submissions/#{other.id}?permanently=true", headers: bearer(deleter)

      expect(response).to have_http_status(:not_found)
      expect(Submission.exists?(other.id)).to be(true)
    end

    it 'answers 403 without the delete scope, even with the read and write scopes' do
      delete "/api/submissions/#{own.id}?permanently=true", headers: bearer(mint(scopes: "#{read_scope} #{write_scope}"))

      expect(response).to have_http_status(:forbidden)
      expect(Submission.exists?(own.id)).to be(true)
    end

    it 'is off when no delete scope is configured' do
      with_env('SERVICE_JWT_API_DELETE_SCOPE' => '') do
        delete "/api/submissions/#{own.id}", headers: bearer(deleter)
      end

      expect(response).to have_http_status(:forbidden)
    end

    it 'writes an audit line naming the service identity and the acting user' do
      allow(Rails.logger).to receive(:info)

      delete "/api/submissions/#{own.id}?permanently=true", headers: bearer(deleter)

      expect(Rails.logger).to have_received(:info).with(
        a_string_including('service_submission_delete', 'svc-client-1', %("user_id":#{editor.id}), %("submission_id":#{own.id}))
      )
      expect(Rails.logger).to have_received(:info).with(a_string_matching(/"at":"\d{4}-\d\d-\d\dT[\d:]+Z"/))
    end

    it 'writes no audit line and does not answer 2xx when the destroy or the archive fails' do
      allow(Rails.logger).to receive(:info)
      allow(Submission).to receive(:find_by).and_return(own)
      allow(own).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed)
      allow(own).to receive(:update!).and_raise(ActiveRecord::RecordInvalid)

      expect { delete "/api/submissions/#{own.id}?permanently=true", headers: bearer(deleter) }
        .to raise_error(ActiveRecord::RecordNotDestroyed)
      expect { delete "/api/submissions/#{own.id}", headers: bearer(deleter) }.to raise_error(ActiveRecord::RecordInvalid)

      expect(Rails.logger).not_to have_received(:info).with(a_string_including('service_submission_delete'))
    end

    it 'still refuses a signed-in editor and an editor with an API token' do
      sign_in(editor)
      delete "/api/submissions/#{own.id}?permanently=true"
      expect(response).to have_http_status(:forbidden)

      delete "/api/submissions/#{own.id}?permanently=true", headers: { 'X-Auth-Token' => editor.access_token.token }
      expect(response).to have_http_status(:forbidden)
      expect(Submission.exists?(own.id)).to be(true)
    end
  end

  it 'answers 401 for an expired token' do
    get '/api/templates', headers: bearer(mint(exp: Time.now.utc.to_i - 120, iat: Time.now.utc.to_i - 300))

    expect(response).to have_http_status(:unauthorized)
  end

  it 'answers 401 for a token that expired 45 seconds ago and accepts one that expired 20 seconds ago' do
    now = Time.now.utc.to_i

    get '/api/templates', headers: bearer(mint(iat: now - 300, exp: now - 45))
    expect(response).to have_http_status(:unauthorized)

    get '/api/templates', headers: bearer(mint(iat: now - 300, exp: now - 20))
    expect(response).to have_http_status(:ok)
  end

  it 'answers 401 for a token that is not valid for another 45 seconds and accepts one valid in 20 seconds' do
    now = Time.now.utc.to_i

    get '/api/templates', headers: bearer(mint(nbf: now + 45))
    expect(response).to have_http_status(:unauthorized)

    get '/api/templates', headers: bearer(mint(nbf: now + 20))
    expect(response).to have_http_status(:ok)
  end

  it 'answers 401 for the wrong audience' do
    get '/api/templates', headers: bearer(mint(aud: 'someone.else'))

    expect(response).to have_http_status(:unauthorized)
  end

  it 'answers 401 for the wrong issuer' do
    get '/api/templates', headers: bearer(mint(iss: 'https://other.example.test'))

    expect(response).to have_http_status(:unauthorized)
  end

  it 'answers 401 for a bad signature' do
    get '/api/templates', headers: bearer(mint(signing_key: OpenSSL::PKey::EC.generate('prime256v1')))

    expect(response).to have_http_status(:unauthorized)
  end

  it 'answers 403 for a subject that is not mapped' do
    get '/api/templates', headers: bearer(mint(sub: 'someone-else'))

    expect(response).to have_http_status(:forbidden)
  end

  context 'when the mapped user may not act' do
    it 'answers 403 for an administrator' do
      editor.update!(role: 'admin')

      get '/api/templates', headers: bearer(mint)

      expect(response).to have_http_status(:forbidden)
    end

    it 'answers 403 for an inactive user' do
      editor.update!(archived_at: Time.current)

      get '/api/templates', headers: bearer(mint)

      expect(response).to have_http_status(:forbidden)
    end

    context 'with a user in another account' do
      let(:clients) { "svc-client-1=#{create(:account).id}:machine@example.test" }

      it 'answers 403' do
        get '/api/templates', headers: bearer(mint)

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  context 'when the feature is not configured' do
    let(:clients) { '' }

    it 'ignores the bearer token' do
      get '/api/templates', headers: bearer(mint)

      expect(response).to have_http_status(:unauthorized)
    end
  end

  context 'with the issuer unset' do
    let(:issuer) { '' }

    it 'ignores the bearer token' do
      get '/api/templates', headers: bearer(mint(iss: 'x'))

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'precedence' do
    it 'keeps the API token path unchanged' do
      get '/api/templates', headers: { 'X-Auth-Token' => editor.access_token.token }

      expect(response).to have_http_status(:ok)
    end

    it 'lets X-Auth-Token win over a bearer token: a bad token is not rescued by a good bearer' do
      get '/api/templates', headers: bearer(mint).merge('X-Auth-Token' => 'not-a-token')

      expect(response).to have_http_status(:unauthorized)
    end

    it 'acts as the mapped user and never as a signed-in user, whatever the cookie says' do
      sign_in(create(:user, account:, email: 'person@example.test'))

      get '/api/user', headers: bearer(mint)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['email']).to eq('machine@example.test')
    end
  end

  describe 'log lines built from request values' do
    let(:evil) { %(x\r\n{"event":"service_delete","user_id":1}\n) }
    let(:lines) { [] }

    def logged_events
      lines.filter_map { |line| JSON.parse(line)['event'] if line.is_a?(String) && line.start_with?('{') }
    end

    before do
      allow(Rails.logger).to receive(:info) { |line| lines << line }
      allow(Rails.logger).to receive(:warn) { |line| lines << line }
    end

    it 'logs a kid and an error message from an unreachable key set as one escaped JSON line' do
      stub_request(:get, jwks_url).to_return(status: 503)
      token = JWT.encode({ iss: issuer, sub: 'svc-client-1', aud: audience, scopes: read_scope,
                           exp: Time.now.utc.to_i + 60 }, ec_key, 'ES256', { kid: evil, typ: 'JWT' })

      get '/api/templates', headers: bearer(token)

      warned = lines.select { |line| line.to_s.include?('service_jwks_unreachable') }
      expect(warned.size).to eq(1)
      expect(warned.first).not_to match(/[\r\n]/)
      expect(JSON.parse(warned.first)['kid']).to eq(evil)
      expect(logged_events).not_to include('service_delete')
    end

    it 'survives a key id with an invalid byte and leaves the next valid request unaffected' do
      b64 = ->(bytes) { Base64.urlsafe_encode64(bytes, padding: false) }
      header = b64.call(+%({"alg":"ES256","kid":"\xFF","typ":"JWT","x":"y"}).b)
      payload = b64.call({ iss: issuer, sub: 'svc-client-1', aud: audience, scopes: read_scope,
                           exp: Time.now.utc.to_i + 60 }.to_json)

      get '/api/templates', headers: bearer("#{header}.#{payload}.#{b64.call('sig')}")
      expect(response.status).to be_in([401, 503])

      get '/api/templates', headers: bearer(mint)
      expect(response).to have_http_status(:ok)
    end

    context 'with a mapped subject that contains line breaks and a fake event' do
      let(:evil) { %(svc\r\n{"event":"service_delete"}) }
      let(:clients) { "#{evil}=#{account.id}:machine@example.test" }

      it 'writes the audit line as one escaped JSON line that cannot forge another' do
        submission = create(:submission, :with_submitters, template:, created_by_user: editor)

        delete "/api/submissions/#{submission.id}", headers: bearer(mint(sub: evil, scopes: delete_scope))

        expect(response).to have_http_status(:ok)
        audit = lines.select { |line| line.to_s.include?('service_submission_delete') }
        expect(audit.size).to eq(1)
        expect(audit.first).not_to match(/[\r\n]/)
        expect(JSON.parse(audit.first)['service_subject']).to eq(evil)
        expect(logged_events.grep(/delete/)).to eq(['service_submission_delete'])
      end
    end
  end

  it 'is refused by the audit export, which has its own verifier' do
    get '/api/admin/audit_events', headers: bearer(mint)

    expect(response).to have_http_status(:forbidden)
  end
end
