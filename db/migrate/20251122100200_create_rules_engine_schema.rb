class CreateRulesEngineSchema < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!
  def up
    # SQL-код для функции, которая проверяет, является ли число простым (Prime)
    execute <<-SQL
      -- Function to determine if an integer is a prime number.
      CREATE OR REPLACE FUNCTION is_prime(num bigint)
      RETURNS boolean
      LANGUAGE plpgsql
      AS $$
      DECLARE
        i integer;
      BEGIN
        -- 1. Handle the known prime numbers 2 and 3 (MUST be done first).
        IF num IN (2, 3) THEN
          RETURN TRUE;
        END IF;
    
        -- 2. Combined quick filter:
        --    Returns FALSE if num <= 1 (not prime by definition),
        --    OR if num is divisible by 2 or 3 (all remaining even numbers and multiples of 3).
        IF num <= 1 OR num % 2 = 0 OR num % 3 = 0 THEN
          RETURN FALSE;
        END IF;
    
        -- 3. Optimized check: Test divisibility starting from 5 with a step of 6.
        -- Checks numbers of the form 6k ± 1 up to the square root of num.
        i := 5;
        WHILE i * i <= num LOOP
          -- Check divisibility by i and i + 2 (e.g., 5 and 7, 11 and 13, etc.)
          IF num % i = 0 OR num % (i + 2) = 0 THEN
            RETURN FALSE;
          END IF;
          i := i + 6;
        END LOOP;
    
        RETURN TRUE;
      END;
      $$;
    SQL


    # ---------------------------------------------------------
    # function-modifiers (change data)
    # ---------------------------------------------------------

    # modifier:  (Monday Multiplier)
    # return new effective_amount
    execute <<-SQL
      CREATE OR REPLACE FUNCTION modifier_monday(p_context JSONB, p_multiplier DECIMAL)
      RETURNS DECIMAL AS $$
      BEGIN
          -- Check if the day is Monday (1 = Monday)
          IF (extract(isodow from (p_context->>'time')::TIMESTAMPTZ) = 1) THEN
              -- Return (load_amount * множитель)
              RETURN (p_context->>'load_amount')::DECIMAL * p_multiplier;
          ELSE
              -- Если не понедельник, возвращаем текущую effective_amount без изменений
              RETURN (p_context->>'effective_amount')::DECIMAL;
          END IF;
      END;
      $$ LANGUAGE plpgsql;
    SQL

    # ---------------------------------------------------------
    # function-validators (check data)
    # ---------------------------------------------------------

    # Validator: daily limit of sum
    execute <<-SQL
      CREATE OR REPLACE FUNCTION rule_daily_limit_amount(p_context JSONB, p_limit DECIMAL)
      RETURNS BOOLEAN AS $$
      DECLARE
          v_daily_total DECIMAL;
      BEGIN
          SELECT COALESCE(SUM(effective_amount), 0)
          INTO v_daily_total
          FROM load_attempts
          WHERE customer_id = p_context->>'customer_id'
            AND status = 'accepted'
            AND time >= date_trunc('day', (p_context->>'time')::TIMESTAMPTZ at time zone 'UTC')
            AND time <  date_trunc('day', (p_context->>'time')::TIMESTAMPTZ at time zone 'UTC') + INTERVAL '1 day';

          -- use effective_amount in context (can be changed by modifier)
          RETURN (v_daily_total + (p_context->>'effective_amount')::DECIMAL) <= p_limit;
      END;
      $$ LANGUAGE plpgsql;
    SQL

    # Validator: daily limit of count
    execute <<-SQL
      CREATE OR REPLACE FUNCTION rule_daily_limit_count(p_context JSONB, p_limit DECIMAL)
      RETURNS BOOLEAN AS $$
      DECLARE
          v_daily_count INT;
      BEGIN
          SELECT COUNT(*)
          INTO v_daily_count
          FROM load_attempts
          WHERE customer_id = p_context->>'customer_id'
            AND status = 'accepted'
            AND time >= date_trunc('day', (p_context->>'time')::TIMESTAMPTZ at time zone 'UTC')
            AND time <  date_trunc('day', (p_context->>'time')::TIMESTAMPTZ at time zone 'UTC') + INTERVAL '1 day';

          RETURN v_daily_count < p_limit;
      END;
      $$ LANGUAGE plpgsql;
    SQL

    # Validator: Weekly limit of sum
    execute <<-SQL
      CREATE OR REPLACE FUNCTION rule_weekly_limit_amount(p_context JSONB, p_limit DECIMAL)
      RETURNS BOOLEAN AS $$
      DECLARE
          v_weekly_total DECIMAL;
      BEGIN
          SELECT COALESCE(SUM(effective_amount), 0)
          INTO v_weekly_total
          FROM load_attempts
          WHERE customer_id = p_context->>'customer_id'
            AND status = 'accepted'
            AND time >= date_trunc('week', (p_context->>'time')::TIMESTAMPTZ at time zone 'UTC')
            AND time <  date_trunc('week', (p_context->>'time')::TIMESTAMPTZ at time zone 'UTC') + INTERVAL '1 week';

          RETURN (v_weekly_total + (p_context->>'effective_amount')::DECIMAL) <= p_limit;
      END;
      $$ LANGUAGE plpgsql;
    SQL

    # Validator: Prime Amount Limit
    execute <<-SQL
      CREATE OR REPLACE FUNCTION rule_prime_amount_limit(p_context JSONB, p_limit DECIMAL)
      RETURNS BOOLEAN AS $$
      BEGIN
          IF NOT (p_context->>'is_prime')::BOOLEAN THEN RETURN TRUE; END IF;
          RETURN (p_context->>'load_amount')::DECIMAL <= p_limit;
      END;
      $$ LANGUAGE plpgsql;
    SQL

    # Validator: Prime Frequency Limit
    execute <<-SQL
      CREATE OR REPLACE FUNCTION rule_prime_daily_count(p_context JSONB, p_limit DECIMAL)
      RETURNS BOOLEAN AS $$
      DECLARE
          v_prime_count INT;
      BEGIN
          IF NOT (p_context->>'is_prime')::BOOLEAN THEN RETURN TRUE; END IF;

          PERFORM pg_advisory_xact_lock(hashtext('global_prime_sanction'));

          SELECT COUNT(*)
          INTO v_prime_count
          FROM load_attempts
          WHERE time::DATE = (p_context->>'time')::TIMESTAMPTZ::DATE
            AND status = 'accepted'
            AND is_prime(id);

          RETURN v_prime_count < p_limit;
      END;
      $$ LANGUAGE plpgsql;
    SQL

    # Main engine
    execute <<-SQL
      CREATE OR REPLACE FUNCTION process_fund_loads(p_json_data JSONB)
      RETURNS TABLE (
          out_load_id BIGINT,
          out_status load_status_type
      ) AS $$
      DECLARE
          v_session_id BIGINT;
          v_record_count INT;
          v_context JSONB;
          
          rec RECORD;
          v_load_id BIGINT;
          v_customer_id TEXT;
          v_amount DECIMAL(19, 2);
          v_time TIMESTAMPTZ;
          v_effective_amount DECIMAL(19, 2);
          v_is_prime BOOLEAN;
          
          rule RECORD;
          v_bool_result BOOLEAN;
          v_decimal_result DECIMAL(19, 2);
          v_status load_status_type;
      BEGIN
          v_record_count := jsonb_array_length(p_json_data);
          INSERT INTO sessions (record_count) VALUES (v_record_count) RETURNING id INTO v_session_id;

          FOR rec IN SELECT * FROM jsonb_to_recordset(p_json_data) AS x(
              id BIGINT, customer_id TEXT, load_amount TEXT, "time" TEXT
          )
          LOOP
              v_load_id := rec.id;
              v_customer_id := rec.customer_id;
              v_time := rec.time::TIMESTAMPTZ;
              v_amount := rec.load_amount::DECIMAL;
              v_effective_amount := v_amount; -- Default effective = amount
              v_status := 'accepted';

              PERFORM pg_advisory_xact_lock(hashtext(v_customer_id));
              v_is_prime := is_prime(v_load_id);

              -- prepare context for rules
              v_context := jsonb_build_object(
                  'load_id', v_load_id,
                  'customer_id', v_customer_id,
                  'load_amount', v_amount,
                  'effective_amount', v_effective_amount, -- Начальное значение
                  'time', v_time,
                  'is_prime', v_is_prime
              );

              -- CYCLE ACCORDING TO THE RULES
              FOR rule IN SELECT * FROM velocity_limits ORDER BY priority ASC
              LOOP
                 IF rule.rule_type = 'modifier' THEN
                      EXECUTE format('SELECT %I($1, $2)', rule.check_function)
                      INTO v_decimal_result
                      USING v_context, rule.value;
                      
                      v_effective_amount := v_decimal_result;
                      v_context := jsonb_set(v_context, '{effective_amount}', to_jsonb(v_effective_amount));
                  ELSIF rule.rule_type = 'validator' THEN
                      EXECUTE format('SELECT %I($1, $2)', rule.check_function)
                      INTO v_bool_result
                      USING v_context, rule.value;

                      IF NOT v_bool_result THEN
                          v_status := rule.failure_status;
                          EXIT; -- Отказ, прерываем проверку правил
                      END IF;
                  END IF;
              END LOOP;

              -- save
              <<save_result>>
              BEGIN
                  INSERT INTO load_attempts (
                      id, session_id, customer_id, load_amount, effective_amount, time, status
                  ) VALUES (
                      v_load_id, v_session_id, v_customer_id, v_amount, v_effective_amount, v_time, v_status
                  );
              EXCEPTION WHEN unique_violation THEN
                  v_status := 'duplicate_ignored';
              END;

              out_load_id := v_load_id;
              out_status := v_status;
              RETURN NEXT;
          END LOOP;
      END;
      $$ LANGUAGE plpgsql;
    SQL
  end

  def down
    execute "DROP FUNCTION IF EXISTS process_fund_loads(jsonb);"
    execute "DROP FUNCTION IF EXISTS modifier_monday(jsonb, decimal);"
    execute "DROP FUNCTION IF EXISTS rule_daily_limit_amount(jsonb, decimal);"
    execute "DROP FUNCTION IF EXISTS rule_daily_limit_count(jsonb, decimal);"
    execute "DROP FUNCTION IF EXISTS rule_weekly_limit_amount(jsonb, decimal);"
    execute "DROP FUNCTION IF EXISTS rule_prime_amount_limit(jsonb, decimal);"
    execute "DROP FUNCTION IF EXISTS rule_prime_daily_count(jsonb, decimal);"
    execute "DROP FUNCTION IF EXISTS is_prime(bigint);" # Изменено с integer на bigint
  end
end
