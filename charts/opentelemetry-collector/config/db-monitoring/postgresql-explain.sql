-- Estimated plans for presets.dbMonitoring.postgresql[].queryPlans (PostgreSQL 16 or later).
-- Run in each database listed in the target's `databases`, as a role that can create objects owned by :owner:
--   psql -v owner=app -v monitor=otel -d orders -f postgresql-explain.sql
-- owner:   the role that owns the application tables. The functions plan as this role.
--          It gets pg_read_all_stats to see statements that other roles run.
-- monitor: the collector's login (the target's `username`).
-- schemas: optional, default public. The schemas the application finds unqualified tables in, in search_path
--          order, for example -v schemas='shop, public'. List only schemas that untrusted roles cannot create in.
-- The functions never execute a statement: EXPLAIN without ANALYZE, in a read-only transaction.
\if :{?schemas}
\else
\set schemas public
\endif
CREATE SCHEMA IF NOT EXISTS otel AUTHORIZATION :"owner";
REVOKE ALL ON SCHEMA otel FROM PUBLIC;
GRANT USAGE ON SCHEMA otel TO :"monitor";
GRANT pg_read_all_stats TO :"owner";

-- The top statements of this database, planned generically as the table owner.
CREATE OR REPLACE FUNCTION otel.explain_top(n int DEFAULT 10)
RETURNS TABLE(queryid bigint, query text, plan text)
LANGUAGE plpgsql STRICT SECURITY DEFINER
SET search_path = pg_catalog, :schemas, pg_temp  -- pg_temp last, so the caller cannot shadow a table
AS $fn$
DECLARE
  r record;
  p json;
BEGIN
  SET TRANSACTION READ ONLY;
  -- Skip a statement whose table is locked, for example by a migration.
  PERFORM set_config('lock_timeout', '1s', true);
  FOR r IN
    SELECT s.queryid AS qid, s.query AS q
    FROM pg_stat_statements s
    WHERE s.dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
      AND s.toplevel
      -- Not statements the collector's login could have run, even after SET ROLE: their functions would run as owner.
      AND NOT pg_has_role(session_user, s.userid, 'MEMBER')
      AND s.query ~* '^\s*(/\*.*?\*/\s*|--[^\n]*\n\s*)*(select|insert|update|delete|with)\s'  -- after leading comments
      AND s.query !~* '(explain_top|pg_stat_|pg_catalog\.|information_schema)'
      AND position(';' IN rtrim(s.query, '; ')) = 0
    ORDER BY s.total_exec_time DESC
    LIMIT n
  LOOP
    BEGIN
      EXECUTE 'EXPLAIN (FORMAT JSON, GENERIC_PLAN) ' || r.q INTO p;
      queryid := r.qid;
      query := r.q;
      plan := p::text;
      RETURN NEXT;
    EXCEPTION WHEN OTHERS THEN
      CONTINUE;
    END;
  END LOOP;
END
$fn$;
ALTER FUNCTION otel.explain_top(int) OWNER TO :"owner";
REVOKE ALL ON FUNCTION otel.explain_top(int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION otel.explain_top(int) TO :"monitor";

-- Statements running now in this database, planned generically from their pg_stat_statements text as the table owner.
CREATE OR REPLACE FUNCTION otel.explain_running(n int DEFAULT 10)
RETURNS TABLE(queryid bigint, query text, plan text)
LANGUAGE plpgsql STRICT SECURITY DEFINER SET search_path = pg_catalog, :schemas, pg_temp AS $fn$
DECLARE r record; p json;
BEGIN
  SET TRANSACTION READ ONLY;
  -- Skip a statement whose table is locked, for example by a migration.
  PERFORM set_config('lock_timeout', '1s', true);
  FOR r IN
    SELECT DISTINCT ON (s.queryid) s.queryid AS qid, s.query AS q
    FROM pg_stat_activity a
    JOIN pg_stat_statements s
      ON s.queryid = a.query_id AND s.toplevel
     AND s.dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
    WHERE a.datname = current_database() AND a.state = 'active'
      AND a.backend_type = 'client backend'
      -- Not statements the collector's login could have run, even after SET ROLE: their functions would run as owner.
      AND NOT pg_has_role(session_user, a.usesysid, 'MEMBER') AND NOT pg_has_role(session_user, s.userid, 'MEMBER')
      AND s.query ~* '^\s*(/\*.*?\*/\s*|--[^\n]*\n\s*)*(select|insert|update|delete|with|table)\s'  -- after leading comments
      AND s.query !~* '(explain_|pg_stat_|pg_catalog\.|information_schema)'
      AND position(';' IN rtrim(s.query, '; ')) = 0
    ORDER BY s.queryid
    LIMIT n
  LOOP
    BEGIN
      EXECUTE 'EXPLAIN (FORMAT JSON, GENERIC_PLAN) ' || r.q INTO p;
      queryid := r.qid; query := r.q; plan := p::text;
      RETURN NEXT;
    EXCEPTION WHEN OTHERS THEN CONTINUE;
    END;
  END LOOP;
END $fn$;
ALTER FUNCTION otel.explain_running(int) OWNER TO :"owner";
REVOKE ALL ON FUNCTION otel.explain_running(int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION otel.explain_running(int) TO :"monitor";
