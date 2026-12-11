\set ON_ERROR_STOP on
BEGIN;
CREATE EXTENSION system_stats;
DO $$
DECLARE
    memory_bytes bigint;
BEGIN
    SELECT total_memory INTO STRICT memory_bytes FROM pg_sys_memory_info();
    IF memory_bytes IS NULL OR memory_bytes <= 0 THEN
        RAISE EXCEPTION 'system_stats did not report positive physical memory';
    END IF;
END;
$$;
ROLLBACK;
