# frozen_string_literal: true

class CreateTermsAcceptances < ActiveRecord::Migration[8.1]
  def change
    # accepted_at is the row's only time; a row is never updated.
    # rubocop:disable-next Rails/CreateTableWithTimestamps
    create_table :terms_acceptances do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.string :version, null: false
      t.datetime :accepted_at, null: false

      t.index %i[user_id version], unique: true
    end
  end
end
