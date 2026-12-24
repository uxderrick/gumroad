# frozen_string_literal: true

class CreateVersionUpgrades < ActiveRecord::Migration[8.1]
  def up
    return if table_exists?(:version_upgrades)

    create_table :version_upgrades do |t|
      t.bigint :source_purchase_id, null: false
      t.bigint :purchase_id, null: false, index: { unique: true }
      t.integer :source_variant_id, null: false
      t.integer :target_variant_id, null: false
      t.integer :credit_cents, null: false
      t.datetime :released_at
      # MySQL allows multiple NULL keys for previous, fully refunded upgrades.
      t.virtual :active_source_id, type: :bigint, as: "if(released_at is null, source_purchase_id, null)"
      t.index :active_source_id, unique: true
      t.index :source_purchase_id
      t.timestamps
    end
  end

  def down
    # Databases that ran the original version still own the table.
    return if connection.select_value("SELECT 1 FROM schema_migrations WHERE version = '20270103000002'")

    drop_table :version_upgrades, if_exists: true
  end
end
