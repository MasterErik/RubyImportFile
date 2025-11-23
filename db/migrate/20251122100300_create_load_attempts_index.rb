class CreateLoadAttemptsIndex < ActiveRecord::Migration[8.1]
  def up
    # Index
    execute <<-SQL
      CREATE INDEX idx_load_attempts_aggregate 
      ON load_attempts (customer_id, status, time) 
      INCLUDE (effective_amount);
    SQL
  end

  def down
    execute "DROP INDEX IF EXISTS idx_load_attempts_aggregate"
  end
end
