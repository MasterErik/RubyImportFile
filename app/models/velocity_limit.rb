class VelocityLimit < ApplicationRecord
  # Define enum for rule_type using the correct PostgresSQL enum type
  enum :rule_type, {
    validator: "validator",
    modifier: "modifier"
  }, prefix: true

  # Define enum for failure_status using the correct PostgresSQL enum type
  enum :failure_status, {
    accepted: "accepted",
    declined_daily_limit: "declined_daily_limit",
    declined_daily_count: "declined_daily_count",
    declined_weekly_limit: "declined_weekly_limit",
    declined_prime_sanction_amount: "declined_prime_sanction_amount",
    declined_prime_sanction_daily: "declined_prime_sanction_daily",
    declined_monday_sanction: "declined_monday_sanction",
    error_invalid_data: "error_invalid_data",
    duplicate_ignored: "duplicate_ignored"
  }, prefix: true

  validates :slug, presence: true, uniqueness: { index: true }
  validates :value, presence: true,
            numericality: { precision: 19, scale: 2 }
  validates :check_function, :priority, presence: true
  validates :priority, numericality: {
    only_integer: true,
    greater_than_or_equal_to: 0  # Changed to match database default
  }

  scope :ordered, -> { order(priority: :asc) }
end
