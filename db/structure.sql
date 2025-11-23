SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: load_status_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.load_status_type AS ENUM (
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


--
-- Name: rule_type_enum; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.rule_type_enum AS ENUM (
    'validator',
    'modifier'
);


--
-- Name: is_prime(bigint); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_prime(num bigint) RETURNS boolean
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


--
-- Name: modifier_monday(jsonb, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.modifier_monday(p_context jsonb, p_multiplier numeric) RETURNS numeric
    LANGUAGE plpgsql
    AS $$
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
      $$;


--
-- Name: process_fund_loads(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.process_fund_loads(p_json_data jsonb) RETURNS TABLE(out_load_id bigint, out_status public.load_status_type)
    LANGUAGE plpgsql
    AS $_$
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
              v_amount := REPLACE(rec.load_amount, '$', '')::DECIMAL;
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
      $_$;


--
-- Name: rule_daily_limit_amount(jsonb, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rule_daily_limit_amount(p_context jsonb, p_limit numeric) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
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
      $$;


--
-- Name: rule_daily_limit_count(jsonb, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rule_daily_limit_count(p_context jsonb, p_limit numeric) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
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
      $$;


--
-- Name: rule_prime_amount_limit(jsonb, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rule_prime_amount_limit(p_context jsonb, p_limit numeric) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
      BEGIN
          IF NOT (p_context->>'is_prime')::BOOLEAN THEN RETURN TRUE; END IF;
          RETURN (p_context->>'load_amount')::DECIMAL <= p_limit;
      END;
      $$;


--
-- Name: rule_prime_daily_count(jsonb, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rule_prime_daily_count(p_context jsonb, p_limit numeric) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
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
      $$;


--
-- Name: rule_weekly_limit_amount(jsonb, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rule_weekly_limit_amount(p_context jsonb, p_limit numeric) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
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
      $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: load_attempts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.load_attempts (
    id bigint NOT NULL,
    created_at timestamp(6) without time zone DEFAULT now() NOT NULL,
    customer_id character varying NOT NULL,
    effective_amount numeric(19,2) NOT NULL,
    load_amount numeric(19,2) NOT NULL,
    session_id bigint NOT NULL,
    status public.load_status_type NOT NULL,
    "time" timestamp(6) without time zone NOT NULL
);


--
-- Name: load_attempts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.load_attempts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: load_attempts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.load_attempts_id_seq OWNED BY public.load_attempts.id;


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    id bigint NOT NULL,
    log_date timestamp(6) without time zone DEFAULT now() NOT NULL,
    record_count bigint DEFAULT 0 NOT NULL
);


--
-- Name: sessions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sessions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sessions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sessions_id_seq OWNED BY public.sessions.id;


--
-- Name: velocity_limits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.velocity_limits (
    id bigint NOT NULL,
    check_function character varying NOT NULL,
    created_at timestamp without time zone DEFAULT now() NOT NULL,
    description character varying,
    failure_status public.load_status_type,
    priority integer DEFAULT 0 NOT NULL,
    rule_type public.rule_type_enum DEFAULT 'validator'::public.rule_type_enum NOT NULL,
    slug character varying NOT NULL,
    updated_at timestamp without time zone DEFAULT now() NOT NULL,
    value numeric(19,2) NOT NULL
);


--
-- Name: velocity_limits_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.velocity_limits_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: velocity_limits_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.velocity_limits_id_seq OWNED BY public.velocity_limits.id;


--
-- Name: load_attempts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.load_attempts ALTER COLUMN id SET DEFAULT nextval('public.load_attempts_id_seq'::regclass);


--
-- Name: sessions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions ALTER COLUMN id SET DEFAULT nextval('public.sessions_id_seq'::regclass);


--
-- Name: velocity_limits id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.velocity_limits ALTER COLUMN id SET DEFAULT nextval('public.velocity_limits_id_seq'::regclass);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: load_attempts load_attempts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.load_attempts
    ADD CONSTRAINT load_attempts_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: velocity_limits velocity_limits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.velocity_limits
    ADD CONSTRAINT velocity_limits_pkey PRIMARY KEY (id);


--
-- Name: idx_load_attempts_aggregate; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_load_attempts_aggregate ON public.load_attempts USING btree (customer_id, status, "time") INCLUDE (effective_amount);


--
-- Name: index_load_attempts_on_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_load_attempts_on_session_id ON public.load_attempts USING btree (session_id);


--
-- Name: index_velocity_limits_on_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_velocity_limits_on_slug ON public.velocity_limits USING btree (slug);


--
-- Name: load_attempts fk_rails_7499d2514d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.load_attempts
    ADD CONSTRAINT fk_rails_7499d2514d FOREIGN KEY (session_id) REFERENCES public.sessions(id);


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20251122100300'),
('20251122100200'),
('20251122100100'),
('20251122100000');

