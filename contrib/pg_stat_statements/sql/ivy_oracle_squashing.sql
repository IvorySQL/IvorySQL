--
-- Verify Oracle-mode constant length calculation when JumbleQuery records
-- duplicated squashed lists (e.g. BETWEEN and composite row expansion).
--
CREATE EXTENSION pg_stat_statements;
SELECT pg_stat_statements_reset() IS NOT NULL AS t;

SELECT (ARRAY[1, 2, 3]) BETWEEN ARRAY[1, 2] AND ARRAY[4, 5];
SELECT (ROW(ARRAY[1, 2], ARRAY[1, 2, 3])).*;

CREATE TABLE test_ora_squash_comp(x integer);
CREATE FUNCTION test_ora_squash_f(a integer[], out x integer, out y integer) RETURNS record AS $$
BEGIN
    x := a[1];
    y := a[2];
END;
$$ LANGUAGE plpgsql;
/

SELECT ((test_ora_squash_f(array[1, 2]))).* FROM test_ora_squash_comp;
SELECT ((test_ora_squash_f(array[1, 2, 3]))).* FROM test_ora_squash_comp;

SELECT query, calls
FROM pg_stat_statements
WHERE query LIKE 'SELECT%'
ORDER BY query COLLATE "POSIX";

DROP FUNCTION test_ora_squash_f;
DROP TABLE test_ora_squash_comp;
DROP EXTENSION pg_stat_statements;
