-- Preserve the BINARY_DOUBLE result type for aggregate and window calls.
CREATE FUNCTION sys.binary_double_larger(sys.binary_double, sys.binary_double)
RETURNS sys.binary_double
AS 'float8larger'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.max(sys.binary_double) (
  SFUNC = sys.binary_double_larger,
  STYPE = sys.binary_double,
  COMBINEFUNC = sys.binary_double_larger,
  PARALLEL = SAFE,
  SORTOP = OPERATOR(sys.>)
);

CREATE FUNCTION sys.binary_double_smaller(sys.binary_double, sys.binary_double)
RETURNS sys.binary_double
AS 'float8smaller'
LANGUAGE internal IMMUTABLE STRICT PARALLEL SAFE;

CREATE AGGREGATE sys.min(sys.binary_double) (
  SFUNC = sys.binary_double_smaller,
  STYPE = sys.binary_double,
  COMBINEFUNC = sys.binary_double_smaller,
  PARALLEL = SAFE,
  SORTOP = OPERATOR(sys.<)
);
