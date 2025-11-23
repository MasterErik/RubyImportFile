class CreateFundLoadSchema < ActiveRecord::Migration[8.1]
  def change
    create_table :velocity_limits do |t|
      t.string :slug, null: false
      t.decimal :value, precision: 19, scale: 2, null: false
      t.string :check_function, null: false
      t.column :rule_type, :rule_type_enum, null: false, default: 'validator' # Новое поле
      t.column :failure_status, :load_status_type # Может быть NULL для модификаторов
      t.string :description
      t.integer :priority, default: 0, null: false
      t.timestamp :created_at, null: false, default: -> { 'NOW()' }
      t.timestamp :updated_at, null: false, default: -> { 'NOW()' }
    end

    add_index :velocity_limits, :slug, unique: true

    create_table :sessions do |t|
      t.datetime :log_date, default: -> { 'NOW()' }, null: false
      t.bigint :record_count, default: 0, null: false
    end

    create_table :load_attempts, id: false do |t|
      t.bigint :id, null: false, primary_key: true
      t.references :session, null: false, foreign_key: true
      t.string :customer_id, null: false
      t.decimal :load_amount, precision: 19, scale: 2, null: false
      t.decimal :effective_amount, precision: 19, scale: 2, null: false
      t.datetime :time, null: false
      t.column :status, :load_status_type, null: false
      t.datetime :created_at, default: -> { 'NOW()' }, null: false
    end
  end
end
