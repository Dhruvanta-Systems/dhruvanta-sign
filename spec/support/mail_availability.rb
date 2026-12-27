# frozen_string_literal: true

# The test environment has no mail server but delivers to the test adapter, so specs treat mail
# as available. A spec of the unavailable case calls the original or returns true.
RSpec.configure do |config|
  config.before { allow(Accounts).to receive(:mail_undeliverable?).and_return(false) }
end
