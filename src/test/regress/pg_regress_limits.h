/*-------------------------------------------------------------------------
 *
 * pg_regress_limits.h
 *	  Concurrency option parsing for the three regression test drivers.
 *
 * src/test/regress/pg_regress_limits.h
 *-------------------------------------------------------------------------
 */
#ifndef PG_REGRESS_LIMITS_H
#define PG_REGRESS_LIMITS_H

#include <ctype.h>

#include "common/logging.h"
#include "common/string.h"

/*
 * Zero means unlimited.  Require a complete integer so a typo cannot
 * accidentally remove a limit or apply only its numeric prefix.
 */
static inline int
parse_concurrency_limit(const char *value, const char *optname)
{
	char	   *end;
	int			limit;

	errno = 0;
	limit = strtoint(value, &end, 10);
	if (end != value && errno != ERANGE && limit >= 0)
	{
		while (isspace((unsigned char) *end))
			end++;
		if (*end == '\0')
			return limit;
	}

	pg_log_error("invalid value \"%s\" for option %s", value, optname);
	exit(2);
}

#endif							/* PG_REGRESS_LIMITS_H */
