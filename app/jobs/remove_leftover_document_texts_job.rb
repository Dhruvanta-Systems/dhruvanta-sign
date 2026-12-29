# frozen_string_literal: true

# Removes stored document texts whose file is gone: soon after each start of the app, then once a
# day. Every process enqueues it (see config/initializers/reminder_scheduler.rb); the first one
# to claim it runs it.
class RemoveLeftoverDocumentTextsJob
  include Sidekiq::Job

  sidekiq_options queue: :recurrent

  AFTER_START = 'after_start'

  CLAIM_KEY = 'leftover_document_texts:claimed'
  CLAIM_SECONDS = 1.hour.to_i

  DONE_KEY = 'leftover_document_texts:done'
  DONE_SECONDS = 23.hours.to_i

  def perform(occasion = nil)
    return if occasion != AFTER_START && redis('EXISTS', DONE_KEY).to_i.positive?
    return unless redis('SET', CLAIM_KEY, '1', 'NX', 'EX', CLAIM_SECONDS)

    run
  end

  private

  def run
    counts = DocumentMetadatas::RemoveLeftovers.call

    Rails.logger.info(ServiceAuth::LogSafe.line(event: 'leftover_document_texts', **counts))

    redis('SET', DONE_KEY, '1', 'EX', DONE_SECONDS)
  rescue StandardError
    # Sidekiq tries again, so give the claim back.
    redis('DEL', CLAIM_KEY)

    raise
  end

  def redis(*command)
    Sidekiq.redis { |connection| connection.call(*command) }
  end
end
