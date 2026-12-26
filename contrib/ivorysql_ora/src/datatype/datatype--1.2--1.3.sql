-- Replace the aggregates in place so existing views and grants survive.
CREATE FUNCTION sys.number_variance(internal)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_variance'
LANGUAGE C PARALLEL SAFE STRICT IMMUTABLE;

CREATE OR REPLACE AGGREGATE sys.variance(sys.number) (
  SFUNC = sys.number_accum,
  FINALFUNC = sys.number_variance,
  MSFUNC = sys.number_accum,
  MINVFUNC = sys.number_accum_inv,
  MFINALFUNC = sys.number_variance,
  STYPE = internal,
  SSPACE = 128,
  MSTYPE = internal,
  MSSPACE = 128
);

CREATE FUNCTION sys.number_stddev(internal)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_number_stddev'
LANGUAGE C PARALLEL SAFE STRICT IMMUTABLE;

CREATE OR REPLACE AGGREGATE sys.stddev(sys.number) (
  SFUNC = sys.number_accum,
  FINALFUNC = sys.number_stddev,
  MSFUNC = sys.number_accum,
  MINVFUNC = sys.number_accum_inv,
  MFINALFUNC = sys.number_stddev,
  STYPE = internal,
  SSPACE = 128,
  MSTYPE = internal,
  MSSPACE = 128
);
