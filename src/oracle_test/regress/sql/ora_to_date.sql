--
-- ORA_TO_DATE
-- Oracle-compatible TO_DATE and TO_TIMESTAMP format-model coverage
--

-- YY keeps the current century, while RR applies Oracle's 00-49/50-99 rule.
WITH current_year AS (SELECT extract(year FROM current_date)::int AS y)
SELECT extract(year FROM to_date('75', 'YY'))::int =
       (y / 100) * 100 + 75 AS yy_current_century
FROM current_year;

WITH current_year AS (SELECT extract(year FROM current_date)::int AS y)
SELECT extract(year FROM to_date('49', 'RR'))::int =
       CASE WHEN y % 100 <= 49 THEN (y / 100) * 100 + 49
            ELSE ((y / 100) + 1) * 100 + 49 END AS rr_low
FROM current_year;

WITH current_year AS (SELECT extract(year FROM current_date)::int AS y)
SELECT extract(year FROM to_date('50', 'RR'))::int =
       CASE WHEN y % 100 <= 49 THEN ((y / 100) - 1) * 100 + 50
            ELSE (y / 100) * 100 + 50 END AS rr_high
FROM current_year;

-- NLS_DATE_FORMAT supplies the omitted format model.
SET nls_date_format = 'YYYY-MM-DD';
SELECT to_date('2024-02-29') = DATE '2024-02-29' AS nls_date_format;
RESET nls_date_format;

-- Oracle empty-string-to-NULL behavior applies to TO_DATE.
SELECT to_date('', 'YYYY-MM-DD') IS NULL AS empty_is_null;

-- FF6 preserves fractional seconds in TO_TIMESTAMP.
SELECT to_timestamp('2024-02-29 12:34:56.123456',
                    'YYYY-MM-DD HH24:MI:SS.FF6') =
       TIMESTAMP '2024-02-29 12:34:56.123456' AS fractional_seconds;

-- FX requires exact separators and width.
DO $$
DECLARE
    rejected boolean := false;
BEGIN
    BEGIN
        PERFORM to_date('2026-5-15', 'FXYYYY-MM-DD');
    EXCEPTION WHEN OTHERS THEN
        rejected := true;
    END;
    IF rejected THEN
        RAISE NOTICE 'FX rejected short month';
    ELSE
        RAISE EXCEPTION 'FX accepted short month';
    END IF;
END
$$;

-- Invalid month and non-numeric input must be rejected.
DO $$
DECLARE
    rejected boolean := false;
BEGIN
    BEGIN
        PERFORM to_date('2024-13-15', 'YYYY-MM-DD');
    EXCEPTION WHEN OTHERS THEN
        rejected := true;
    END;
    IF rejected THEN
        RAISE NOTICE 'invalid month rejected';
    ELSE
        RAISE EXCEPTION 'invalid month accepted';
    END IF;
END
$$;

DO $$
DECLARE
    rejected boolean := false;
BEGIN
    BEGIN
        PERFORM to_date('not-a-date', 'YYYY-MM-DD');
    EXCEPTION WHEN OTHERS THEN
        rejected := true;
    END;
    IF rejected THEN
        RAISE NOTICE 'non-numeric input rejected';
    ELSE
        RAISE EXCEPTION 'non-numeric input accepted';
    END IF;
END
$$;
