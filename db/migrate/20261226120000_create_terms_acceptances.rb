# frozen_string_literal: true

class CreateTermsAcceptances < ActiveRecord::Migration[8.1]
  def up
    # The foreign key locks users for a moment; give up rather than wait behind a long transaction.
    execute "SET LOCAL lock_timeout = '5s'" if adapter_name == 'PostgreSQL'

    # accepted_at is the row's only time; a row is never updated.
    # rubocop:disable-next Rails/CreateTableWithTimestamps
    create_table :terms_acceptances do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.string :version, null: false
      t.datetime :accepted_at, null: false

      t.index %i[user_id version], unique: true
    end
  end

  def down
    drop_table :terms_acceptances
  end
end
