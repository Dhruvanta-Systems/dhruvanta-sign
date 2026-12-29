# frozen_string_literal: true

Rails.application.config.after_initialize do
  next if Rails.env.test? || Docuseal.multitenant?

  # Once after each start, when the worker is up as well.
  Thread.new do
    sleep 2.minutes.to_i
    RemoveLeftoverDocumentTextsJob.perform_async(RemoveLeftoverDocumentTextsJob::AFTER_START)
  rescue StandardError => e
    Rails.logger.error("Scheduler error: #{e.message}")
  end

  Thread.new do
    loop do
      sleep 1.hour.to_i
      ProcessSubmitterRemindersJob.perform_async
      ProcessDocumentExpiryCheckJob.perform_async if Time.current.hour == 9
      RemoveLeftoverDocumentTextsJob.perform_async # runs once a day, whoever asks first
    rescue StandardError => e
      Rails.logger.error("Scheduler error: #{e.message}")
    end
  end
end
