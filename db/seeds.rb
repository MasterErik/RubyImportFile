# db/seeds.rb

puts "Загрузка системных лимитов (Velocity Limits)..."

# Массив данных, аналогичный содержимому velocity_limits.yml
limits_data = [
  {
    slug: 'monday_mod',
    value: 2.00,
    check_function: 'modifier_monday',
    rule_type: 'modifier',
    failure_status: nil,
    description: 'Double amount on Mondays',
    priority: 1
  },
  {
    slug: 'prime_amt',
    value: 9999.00,
    check_function: 'rule_prime_amount_limit',
    rule_type: 'validator',
    failure_status: 'declined_prime_sanction_amount',
    description: 'Max amount for Prime ID',
    priority: 5
  },
  {
    slug: 'prime_cnt',
    value: 1.00,
    check_function: 'rule_prime_daily_count',
    rule_type: 'validator',
    failure_status: 'declined_prime_sanction_daily',
    description: 'Max 1 Prime ID load per day',
    priority: 6
  },
  {
    slug: 'daily_cnt',
    value: 3.00,
    check_function: 'rule_daily_limit_count',
    rule_type: 'validator',
    failure_status: 'declined_daily_count',
    description: 'Max loads per day',
    priority: 10
  },
  {
    slug: 'daily_amt',
    value: 5000.00,
    check_function: 'rule_daily_limit_amount',
    rule_type: 'validator',
    failure_status: 'declined_daily_limit',
    description: 'Max amount per day',
    priority: 20
  },
  {
    slug: 'weekly_amt',
    value: 20000.00,
    check_function: 'rule_weekly_limit_amount',
    rule_type: 'validator',
    failure_status: 'declined_weekly_limit',
    description: 'Max amount per week',
    priority: 30
  }
]

# Используем find_or_create_by!, чтобы избежать дублирования данных
# Если запись с таким slug уже существует, она не будет создана повторно
limits_data.each do |data|
  VelocityLimit.find_or_create_by!(slug: data[:slug]) do |limit|
    limit.value            = data[:value]
    limit.check_function   = data[:check_function]
    limit.rule_type        = data[:rule_type]
    limit.failure_status   = data[:failure_status]
    limit.description      = data[:description]
    limit.priority         = data[:priority]
  end
end

puts "✅ Готово. Загружено #{VelocityLimit.count} лимитов."
