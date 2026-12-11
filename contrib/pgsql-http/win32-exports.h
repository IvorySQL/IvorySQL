#include "postgres.h"
#include "fmgr.h"

extern PGDLLEXPORT Datum http_reset_curlopt(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum http_list_curlopt(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum http_set_curlopt(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum http_request(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum urlencode(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum urlencode_jsonb(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum bytea_to_text(PG_FUNCTION_ARGS);
extern PGDLLEXPORT Datum text_to_bytea(PG_FUNCTION_ARGS);
