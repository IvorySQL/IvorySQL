/*-------------------------------------------------------------------------
 * Copyright 2026 IvorySQL Global Development Team
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * Implementation of Oracle's UTL_INADDR package.
 * This module is part of ivorysql_ora extension.
 *
 * Provides GET_HOST_ADDRESS and GET_HOST_NAME using PostgreSQL's portable
 * pg_getaddrinfo_all() / pg_getnameinfo_all() wrappers.
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_inaddr/utl_inaddr.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <unistd.h>

#include "common/ip.h"
#include "fmgr.h"
#include "utils/builtins.h"

#ifndef NI_MAXHOST
#define NI_MAXHOST 1025
#endif

PG_FUNCTION_INFO_V1(ivorysql_utl_inaddr_get_host_address);
PG_FUNCTION_INFO_V1(ivorysql_utl_inaddr_get_host_name);

/*
 * resolve_host_to_ip
 *
 * Resolve hostname to a numeric IP string (preferring IPv4 over IPv6).
 * Returns true on success and writes the NUL-terminated address into outbuf.
 */
static bool
resolve_host_to_ip(const char *hostname, char *outbuf, size_t outlen)
{
	struct addrinfo hints;
	struct addrinfo *addrs = NULL;
	struct addrinfo *chosen = NULL;
	struct addrinfo *p;
	int			ret;

	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;

	ret = pg_getaddrinfo_all(hostname, NULL, &hints, &addrs);
	if (ret != 0 || addrs == NULL)
	{
		if (addrs != NULL)
			pg_freeaddrinfo_all(hints.ai_family, addrs);
		return false;
	}

	/* Prefer IPv4 when available, otherwise fall back to the first IPv6 entry. */
	for (p = addrs; p != NULL; p = p->ai_next)
	{
		if (p->ai_family == AF_INET)
		{
			chosen = p;
			break;
		}
		if (chosen == NULL && p->ai_family == AF_INET6)
			chosen = p;
	}

	if (chosen == NULL)
	{
		pg_freeaddrinfo_all(hints.ai_family, addrs);
		return false;
	}

	ret = pg_getnameinfo_all((const struct sockaddr_storage *) chosen->ai_addr,
							 chosen->ai_addrlen,
							 outbuf, (int) outlen,
							 NULL, 0,
							 NI_NUMERICHOST);
	pg_freeaddrinfo_all(hints.ai_family, addrs);

	return (ret == 0 && outbuf[0] != '\0');
}

/*
 * ivorysql_utl_inaddr_get_host_address
 *
 * Implements UTL_INADDR.GET_HOST_ADDRESS(host IN VARCHAR2 DEFAULT NULL).
 * When host is NULL or empty, resolves the local host's IP address (falling
 * back to localhost / 127.0.0.1 if the container hostname is unmapped).
 */
Datum
ivorysql_utl_inaddr_get_host_address(PG_FUNCTION_ARGS)
{
	char		hostbuf[NI_MAXHOST];
	char		ipbuf[NI_MAXHOST];
	char	   *host = NULL;

	if (!PG_ARGISNULL(0))
	{
		host = text_to_cstring(PG_GETARG_TEXT_PP(0));
		if (host[0] == '\0')
			host = NULL;
	}

	if (host == NULL)
	{
		if (gethostname(hostbuf, sizeof(hostbuf)) == 0)
		{
			hostbuf[sizeof(hostbuf) - 1] = '\0';
			if (hostbuf[0] != '\0' &&
				resolve_host_to_ip(hostbuf, ipbuf, sizeof(ipbuf)))
				PG_RETURN_TEXT_P(cstring_to_text(ipbuf));
		}

		if (resolve_host_to_ip("localhost", ipbuf, sizeof(ipbuf)))
			PG_RETURN_TEXT_P(cstring_to_text(ipbuf));

		PG_RETURN_TEXT_P(cstring_to_text("127.0.0.1"));
	}

	if (!resolve_host_to_ip(host, ipbuf, sizeof(ipbuf)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29257: host %s unknown", host)));

	PG_RETURN_TEXT_P(cstring_to_text(ipbuf));
}

/*
 * ivorysql_utl_inaddr_get_host_name
 *
 * Implements UTL_INADDR.GET_HOST_NAME(ip IN VARCHAR2 DEFAULT NULL).
 * When ip is NULL or empty, returns the local host's name.
 * Otherwise validates that ip is a numeric IPv4/IPv6 address and performs
 * reverse name lookup.
 */
Datum
ivorysql_utl_inaddr_get_host_name(PG_FUNCTION_ARGS)
{
	char		hostbuf[NI_MAXHOST];
	char	   *ip = NULL;
	struct addrinfo hints;
	struct addrinfo *addrs = NULL;
	int			ret;

	if (!PG_ARGISNULL(0))
	{
		ip = text_to_cstring(PG_GETARG_TEXT_PP(0));
		if (ip[0] == '\0')
			ip = NULL;
	}

	if (ip == NULL)
	{
		if (gethostname(hostbuf, sizeof(hostbuf)) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_SYSTEM_ERROR),
					 errmsg("could not determine local host name: %m")));
		hostbuf[sizeof(hostbuf) - 1] = '\0';
		PG_RETURN_TEXT_P(cstring_to_text(hostbuf));
	}

	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	hints.ai_flags = AI_NUMERICHOST;

	ret = pg_getaddrinfo_all(ip, NULL, &hints, &addrs);
	if (ret != 0 || addrs == NULL)
	{
		if (addrs != NULL)
			pg_freeaddrinfo_all(hints.ai_family, addrs);
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29257: host %s unknown", ip)));
	}

	ret = pg_getnameinfo_all((const struct sockaddr_storage *) addrs->ai_addr,
							 addrs->ai_addrlen,
							 hostbuf, sizeof(hostbuf),
							 NULL, 0,
							 NI_NAMEREQD);
	pg_freeaddrinfo_all(hints.ai_family, addrs);

	if (ret != 0 || hostbuf[0] == '\0')
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29257: host %s unknown", ip)));

	PG_RETURN_TEXT_P(cstring_to_text(hostbuf));
}
