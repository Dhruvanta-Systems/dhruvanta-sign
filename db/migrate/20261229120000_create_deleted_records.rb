# frozen_string_literal: true

class CreateDeletedRecords < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '5s'" if adapter_name == 'PostgreSQL'

    # A row is written once and never updated, so it needs no timestamps.
    # rubocop:disable-next Rails/CreateTableWithTimestamps
    create_table :deleted_records do |t|
      t.string :record_type, null: false
      t.bigint :record_id, null: false
      t.datetime :record_created_at, null: false
      t.datetime :deleted_at, null: false

      t.index %i[record_type record_id record_created_at], unique: true, name: 'index_deleted_records_on_record'
      t.index :deleted_at
    end
  end

  def down
    drop_table :deleted_records
  end
end
