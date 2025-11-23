class CreateTypes < ActiveRecord::Migration[8.1]
  def up
    execute <<-SQL
      CREATE TYPE load_status_type AS ENUM (
        'accepted',
        'declined_daily_limit',
        'declined_daily_count',
        'declined_weekly_limit',
        'declined_prime_sanction_amount',
        'declined_prime_sanction_daily',
        'declined_monday_sanction',
        'error_invalid_data',
        'duplicate_ignored'
      );
    SQL

    execute "CREATE TYPE rule_type_enum AS ENUM ('validator', 'modifier');"
  end

  def down
    execute "DROP TYPE IF EXISTS load_status_type"
    execute "DROP TYPE IF EXISTS rule_type_enum;"
  end
end
