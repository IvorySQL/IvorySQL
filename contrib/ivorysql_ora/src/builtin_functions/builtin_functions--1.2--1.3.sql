/* STATS_MODE */
/*
 * Return the most frequent non-null value, choosing the first
 * value in sort order when multiple values have equal frequencies.
 * The transition state supports spilling to temporary files.
 */
CREATE FUNCTION sys.stats_mode_transfn(internal, anycompatible)
RETURNS internal
AS 'MODULE_PATHNAME', 'stats_mode_transfn'
LANGUAGE C
CALLED ON NULL INPUT
PARALLEL SAFE;

CREATE FUNCTION sys.stats_mode_finalfn(internal, anycompatible)
RETURNS anycompatible
AS 'MODULE_PATHNAME', 'stats_mode_finalfn'
LANGUAGE C
CALLED ON NULL INPUT
PARALLEL SAFE;

CREATE AGGREGATE sys.stats_mode(anycompatible) (
    SFUNC           = sys.stats_mode_transfn,
    STYPE           = internal,
    FINALFUNC       = sys.stats_mode_finalfn,
    FINALFUNC_EXTRA,
    PARALLEL        = SAFE
);
/* End - STATS_MODE */
