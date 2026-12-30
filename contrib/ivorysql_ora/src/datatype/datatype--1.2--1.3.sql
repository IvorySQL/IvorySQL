/*
 * These overloads were installed as IMMUTABLE in extension version 1.2,
 * although their C implementations convert zoned values using the session
 * TimeZone. Update existing installations to the STABLE declarations used
 * by the version 1.3 install script.
 */
ALTER FUNCTION sys.oradate_mi_oratimestampltz(sys.oradate, sys.oratimestamptz) STABLE;
ALTER FUNCTION sys.oradate_mi_oratimestampltz(sys.oradate, sys.oratimestampltz) STABLE;
ALTER FUNCTION sys.oradate_mi_oratimestampltz(sys.oratimestamp, sys.oratimestamptz) STABLE;
ALTER FUNCTION sys.oradate_mi_oratimestampltz(sys.oratimestamp, sys.oratimestampltz) STABLE;

ALTER FUNCTION sys.oratimestampltz_mi_oradate(sys.oratimestamptz, sys.oradate) STABLE;
ALTER FUNCTION sys.oratimestampltz_mi_oradate(sys.oratimestamptz, sys.oratimestamp) STABLE;
ALTER FUNCTION sys.oratimestampltz_mi_oradate(sys.oratimestampltz, sys.oradate) STABLE;
ALTER FUNCTION sys.oratimestampltz_mi_oradate(sys.oratimestampltz, sys.oratimestamp) STABLE;

ALTER FUNCTION sys.oratimestamptz_mi_number(sys.oratimestamptz, sys.number) STABLE;
ALTER FUNCTION sys.oratimestamptz_pl_number(sys.oratimestamptz, sys.number) STABLE;
ALTER FUNCTION sys.oratimestampltz_mi_number(sys.oratimestampltz, sys.number) STABLE;
ALTER FUNCTION sys.oratimestampltz_pl_number(sys.oratimestampltz, sys.number) STABLE;

ALTER FUNCTION sys.number_pl_oratimestamptz(sys.number, sys.oratimestamptz) STABLE;
ALTER FUNCTION sys.number_pl_oratimestampltz(sys.number, sys.oratimestampltz) STABLE;
