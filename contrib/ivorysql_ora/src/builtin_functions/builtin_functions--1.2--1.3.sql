-- A NULL array signals conversion failure. A NULL element preserves SQL NULL.
CREATE FUNCTION sys.ora_try_to_number(text)
RETURNS sys.number[]
AS 'MODULE_PATHNAME', 'ora_try_numeric'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_try_to_number(text, text)
RETURNS sys.number[]
AS 'MODULE_PATHNAME', 'ora_try_numeric'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_try_to_binary_float(text)
RETURNS sys.binary_float[]
AS 'MODULE_PATHNAME', 'ora_try_numeric'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_try_to_binary_float(text, text)
RETURNS sys.binary_float[]
AS 'MODULE_PATHNAME', 'ora_try_numeric'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_try_to_binary_double(text)
RETURNS sys.binary_double[]
AS 'MODULE_PATHNAME', 'ora_try_numeric'
LANGUAGE C STABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_try_to_binary_double(text, text)
RETURNS sys.binary_double[]
AS 'MODULE_PATHNAME', 'ora_try_numeric'
LANGUAGE C STABLE PARALLEL SAFE;
