# frozen_string_literal: true

module ServiceAuth
  # Lets another service call /api with `Authorization: Bearer <JWT>` instead of a
  # person's API token. Off unless every one of these is set:
  #
  #   SERVICE_JWT_JWKS_URL, SERVICE_JWT_AUDIENCE, SERVICE_JWT_ISSUER (the issuer is
  #   required on this path) and SERVICE_JWT_API_CLIENTS.
  #
  #   SERVICE_JWT_API_READ_SCOPE   scope required for GET and HEAD
  #   SERVICE_JWT_API_WRITE_SCOPE  scope required for POST, PUT, PATCH and DELETE
  #   SERVICE_JWT_API_DELETE_SCOPE scope that lets the service delete or archive the
  #                                submissions its own mapped user created; off unless set,
  #                                and never implied by the read or write scope
  #   SERVICE_JWT_API_CLIENTS      comma separated `sub=account_id:user_email`
  #
  # The token carries no account claim of this application, so the mapping above is
  # the authority: the request acts as that one user, who must be active, belong to
  # that account and not be an administrator. A subject that is not listed is refused.
  module ApiClients
    Client = Struct.new(:account_id, :email)

    module_function

    def enabled?
      %w[SERVICE_JWT_JWKS_URL SERVICE_JWT_AUDIENCE SERVICE_JWT_ISSUER SERVICE_JWT_API_CLIENTS].all? { |name| env(name).present? }
    end

    def issuer
      env('SERVICE_JWT_ISSUER')
    end

    # The scope a request of this HTTP method needs, or nil when none is configured.
    def scope_for(http_method)
      case http_method.to_s.upcase
      when 'GET', 'HEAD' then env('SERVICE_JWT_API_READ_SCOPE').presence
      when 'POST', 'PUT', 'PATCH', 'DELETE' then env('SERVICE_JWT_API_WRITE_SCOPE').presence
      end
    end

    def delete_scope
      env('SERVICE_JWT_API_DELETE_SCOPE').presence
    end

    def clients
      env('SERVICE_JWT_API_CLIENTS').split(',').each_with_object({}) do |entry, result|
        subject, target = entry.strip.split('=', 2)
        account_id, email = target.to_s.split(':', 2)
        next if subject.blank? || !account_id.to_s.match?(/\A\d{1,18}\z/) || email.blank?

        result[subject.strip] = Client.new(account_id.to_i, email.strip.downcase)
      end
    end

    # @return [User, nil] the user the subject acts as, or nil when it may not act
    def user_for(subject)
      client = clients[subject.to_s]
      return unless client

      user = User.active.find_by(account_id: client.account_id, email: client.email)

      user if user && user.role != User::ADMIN_ROLE && user.active_for_authentication?
    end

    def env(name)
      ENV.fetch(name, '').strip
    end
  end
end
