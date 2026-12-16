# frozen_string_literal: true

Rails.application.config.after_initialize do
  next if Rails.env.test?

  Docuseal.apply_default_url_options!
end
