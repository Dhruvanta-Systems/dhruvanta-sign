# frozen_string_literal: true

# An accept step without readable terms stops the boot (see TermsOfUse).
Rails.application.config.after_initialize { TermsOfUse.verify! }
