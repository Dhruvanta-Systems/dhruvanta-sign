# frozen_string_literal: true

# A restored database stays closed until its deletions are applied (see DeletionList).
Rails.application.config.after_initialize { DeletionList.verify_start! }
