CREATE EXTENSION pg_get_functiondef;
SELECT pg_get_functiondef();
SELECT pg_get_functiondef(1, 2, 3);
SELECT * FROM pg_get_functiondef(1, 2, 3);
SELECT pg_get_functiondef('char_length', 'substring');
-- NULL arguments should return empty set instead of crashing or returning bogus oid 0
SELECT * FROM pg_get_functiondef(VARIADIC NULL::text[]);
SELECT * FROM pg_get_functiondef(3::oid, VARIADIC NULL::oid[]);
SELECT * FROM pg_get_functiondef(NULL::oid, 3::oid);
-- Early termination and interleaved SRF calls must not leak SPI state or crash
SELECT pg_get_functiondef(1, 2, 3) LIMIT 1;
DO LANGUAGE plpgsql $$
DECLARE
	r record;
BEGIN
	SELECT pg_get_functiondef(1, 2, 3) INTO r LIMIT 1;
END;
$$;
SELECT (a).oid AS a_oid, (b).oid AS b_oid
FROM (SELECT pg_get_functiondef(1, 2) AS a, pg_get_functiondef(1, 2, 3) AS b) s;
-- Large OIDs (> INT_MAX) and >1664 OIDs should work without signed overflow or targetlist limit
SELECT oid FROM pg_get_functiondef(3000000000::oid, 4294967295::oid);
SELECT count(*) FROM pg_get_functiondef(1::oid, VARIADIC (SELECT array_agg(g::oid) FROM generate_series(1, 1700) g));
DROP EXTENSION pg_get_functiondef;
