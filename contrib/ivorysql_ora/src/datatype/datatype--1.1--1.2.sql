-- Oracle DATE and DAY TO SECOND intervals use the timestamp and interval
-- representations expected by the built-in window frame support function.
CREATE FUNCTION sys.oradate_in_range(sys.oradate, sys.oradate, sys.dsinterval,
                                     pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bool
AS 'in_range_timestamp_interval'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

ALTER OPERATOR FAMILY sys.oradatetime_ops USING btree ADD
    FUNCTION 3 (sys.oradate, sys.dsinterval)
    sys.oradate_in_range(sys.oradate, sys.oradate, sys.dsinterval,
                         pg_catalog.bool, pg_catalog.bool);
