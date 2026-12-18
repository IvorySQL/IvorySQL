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
 * dbms_network_acl_admin--1.0.sql
 *
 * Oracle-compatible DBMS_NETWORK_ACL_ADMIN package (#2053).
 *
 * Provides pure-SQL network Access Control List (ACL) management and host
 * privilege evaluation for Oracle-compatible network packages (UTL_INADDR,
 * UTL_SMTP, UTL_HTTP, UTL_TCP):
 *   - Catalog tables: sys.network_acls (with RAW/bytea aclid),
 *     sys.network_acl_privileges (bound to exact pg_roles.oid or PUBLIC),
 *     sys.network_acl_host_assignments (null-safe unique host/port tuples)
 *   - Data dictionary views: sys.dba_network_acls,
 *     sys.dba_network_acl_privileges, sys.user_network_acl_privileges
 *   - Classic 11g ACL API: CREATE_ACL, DROP_ACL, ADD_PRIVILEGE,
 *     DELETE_PRIVILEGE, ASSIGN_ACL, UNASSIGN_ACL, CHECK_PRIVILEGE,
 *     CHECK_PRIVILEGE_ACLID
 *   - Modern host ACE API (sys.xs_ace_type + scalar overloads) & enforcement:
 *     APPEND_HOST_ACE, REMOVE_HOST_ACE, CHECK_HOST_PRIVILEGE,
 *     ENFORCE_HOST_PRIVILEGE
 *
 * Security & Concurrency model:
 *   - All mutating administration routines require superuser privileges
 *     checked against effective current_user (raising ORA-01031 otherwise).
 *   - Principals are bound to exact pg_roles.oid (or dedicated PUBLIC flag),
 *     preventing case-folding collisions and dropped-role re-creation bypass.
 *   - Host assignment & ACE mutations serialize via transaction advisory
 *     locks + FOR UPDATE row locks and copy-on-write shared ACLs.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_network_acl_admin/dbms_network_acl_admin--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

-- -------------------------------------------------------------------------
-- 1. Catalog Tables & ACE Composite Type
-- -------------------------------------------------------------------------

CREATE TABLE sys.network_acls (
	acl_id		bigserial PRIMARY KEY,
	acl_raw_id	bytea NOT NULL UNIQUE,
	acl_name	text NOT NULL UNIQUE,
	description	text,
	version		bigint NOT NULL DEFAULT 1,
	created_at	timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE sys.network_acl_privileges (
	priv_id			bigserial PRIMARY KEY,
	acl_id			bigint NOT NULL REFERENCES sys.network_acls(acl_id) ON DELETE CASCADE,
	principal_oid	oid,
	is_public		boolean NOT NULL DEFAULT false,
	principal_name	text NOT NULL,
	is_grant		boolean NOT NULL,
	privilege		text NOT NULL,
	start_date		timestamptz,
	end_date		timestamptz,
	position		bigint NOT NULL,
	invert			boolean NOT NULL DEFAULT false,
	CONSTRAINT network_acl_priv_principal_chk CHECK (
		(is_public AND principal_oid IS NULL) OR
		(NOT is_public AND principal_oid IS NOT NULL)
	),
	CONSTRAINT network_acl_priv_dates_chk
		CHECK (start_date IS NULL OR end_date IS NULL OR start_date <= end_date),
	CONSTRAINT network_acl_priv_unique
		UNIQUE NULLS NOT DISTINCT (acl_id, principal_oid, is_public, privilege, is_grant, invert)
);

CREATE INDEX network_acl_privileges_acl_pos_idx
	ON sys.network_acl_privileges (acl_id, position, priv_id);

CREATE TABLE sys.network_acl_host_assignments (
	assign_id	bigserial PRIMARY KEY,
	acl_id		bigint NOT NULL REFERENCES sys.network_acls(acl_id) ON DELETE CASCADE,
	host		text NOT NULL,
	lower_port	integer,
	upper_port	integer,
	CONSTRAINT network_acl_ports_chk CHECK (
		(lower_port IS NULL AND upper_port IS NULL) OR
		(lower_port IS NOT NULL AND upper_port IS NOT NULL
			AND lower_port BETWEEN 1 AND 65535
			AND upper_port BETWEEN lower_port AND 65535)
	),
	CONSTRAINT network_acl_host_port_unique
		UNIQUE NULLS NOT DISTINCT (host, lower_port, upper_port)
);

CREATE INDEX network_acl_host_assignments_acl_idx
	ON sys.network_acl_host_assignments (acl_id);

-- Per-host version anchor serializing port-range overlap checks even under
-- REPEATABLE READ (stale snapshots hit a serialization conflict on UPDATE).
CREATE TABLE sys.network_acl_host_locks (
	host		text PRIMARY KEY,
	version		bigint NOT NULL DEFAULT 1
);

CREATE TYPE sys.xs_ace_type AS (
	principal	text,
	is_grant	boolean,
	privileges	text[],
	start_date	timestamptz,
	end_date	timestamptz,
	invert		boolean
);

REVOKE ALL ON TABLE sys.network_acls FROM PUBLIC;
REVOKE ALL ON TABLE sys.network_acl_privileges FROM PUBLIC;
REVOKE ALL ON TABLE sys.network_acl_host_assignments FROM PUBLIC;
REVOKE ALL ON TABLE sys.network_acl_host_locks FROM PUBLIC;
REVOKE ALL ON SEQUENCE sys.network_acls_acl_id_seq FROM PUBLIC;
REVOKE ALL ON SEQUENCE sys.network_acl_privileges_priv_id_seq FROM PUBLIC;
REVOKE ALL ON SEQUENCE sys.network_acl_host_assignments_assign_id_seq FROM PUBLIC;

-- Register policy tables and their sequences so pg_dump preserves ACL grants,
-- denials, host bindings, and sequence states across logical backup/restore.
SELECT pg_catalog.pg_extension_config_dump('sys.network_acls', '');
SELECT pg_catalog.pg_extension_config_dump('sys.network_acl_privileges', '');
SELECT pg_catalog.pg_extension_config_dump('sys.network_acl_host_assignments', '');
SELECT pg_catalog.pg_extension_config_dump('sys.network_acl_host_locks', '');
SELECT pg_catalog.pg_extension_config_dump('sys.network_acls_acl_id_seq', '');
SELECT pg_catalog.pg_extension_config_dump('sys.network_acl_privileges_priv_id_seq', '');
SELECT pg_catalog.pg_extension_config_dump('sys.network_acl_host_assignments_assign_id_seq', '');

-- Portable logical-restore trigger: when pg_dump/pg_restore replays rows into
-- a target cluster where role OIDs differ, re-resolve principal_name to the
-- exact target role OID and reject unresolvable principals rather than letting
-- stale numeric OIDs silently bind to the wrong role or drop privileges.
CREATE FUNCTION sys.ora_net_acl_priv_restore_trg()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_resolved_oid oid;
BEGIN
	-- Preserve exact source principal_oid during live copy-on-write ACL cloning
	-- (even if the original role was renamed or dropped) so clone never rebinds
	-- an existing grant to a different role that later took the old name.
	IF pg_catalog.current_setting('ivorysql_ora.net_acl_live_clone', true) = 'on' THEN
		RETURN NEW;
	END IF;

	IF COALESCE(NEW.is_public, false) THEN
		NEW.principal_oid := NULL;
		NEW.principal_name := 'PUBLIC';
		RETURN NEW;
	END IF;

	IF NEW.principal_oid IS NOT NULL AND EXISTS (
		SELECT 1
		FROM pg_catalog.pg_roles r
		WHERE r.oid = NEW.principal_oid AND r.rolname = NEW.principal_name
	) THEN
		RETURN NEW;
	END IF;

	SELECT r.oid INTO v_resolved_oid
	FROM pg_catalog.pg_roles r
	WHERE r.rolname = NEW.principal_name;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24244: principal "%" does not exist during ACL privilege load',
			NEW.principal_name
			USING ERRCODE = '22023';
	END IF;

	NEW.principal_oid := v_resolved_oid;
	RETURN NEW;
END;
$func$;

CREATE TRIGGER network_acl_privileges_restore_trg
	BEFORE INSERT ON sys.network_acl_privileges
	FOR EACH ROW
	EXECUTE FUNCTION sys.ora_net_acl_priv_restore_trg();

REVOKE ALL ON FUNCTION sys.ora_net_acl_priv_restore_trg() FROM PUBLIC;

-- -------------------------------------------------------------------------
-- 2. Internal Validation, Principal Resolution, Normalization, and Matching
-- -------------------------------------------------------------------------

-- Generate deterministic-length 16-byte RAW aclid for a new ACL row.
CREATE FUNCTION sys.ora_net_acl_new_raw_id(p_acl_id bigint)
RETURNS bytea
LANGUAGE sql
VOLATILE
SET search_path = pg_catalog, sys
AS $func$
	SELECT decode(
		md5(p_acl_id::text || ':' || clock_timestamp()::text || ':' || pg_backend_pid()::text),
		'hex'
	);
$func$;

-- Return the effective caller role name even inside SECURITY DEFINER functions
-- (honors both SET SESSION AUTHORIZATION and SET ROLE consistently with views).
CREATE FUNCTION sys.ora_net_acl_effective_caller()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = pg_catalog, sys
AS $func$
	SELECT COALESCE(
		NULLIF(NULLIF(pg_catalog.current_setting('role', true), ''), 'none'),
		session_user::text
	);
$func$;

-- Check both effective caller and session_user superuser status (dual-role guard).
CREATE FUNCTION sys.ora_net_acl_is_caller_superuser()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
	SELECT COALESCE(
		(SELECT r.rolsuper
		 FROM pg_catalog.pg_roles r
		 WHERE r.rolname = sys.ora_net_acl_effective_caller()),
		false
	) AND COALESCE(
		(SELECT r.rolsuper
		 FROM pg_catalog.pg_roles r
		 WHERE r.rolname = session_user),
		false
	);
$func$;

CREATE FUNCTION sys.ora_net_acl_require_admin()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	IF NOT sys.ora_net_acl_is_caller_superuser() THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
			USING ERRCODE = '42501';
	END IF;
END;
$func$;

-- Normalize ACL name: relative names are anchored under /sys/acls/.
CREATE FUNCTION sys.ora_net_acl_norm_acl(p_acl text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text;
BEGIN
	IF p_acl IS NULL OR length(btrim(p_acl)) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: invalid ACL name: cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;
	v_acl := btrim(p_acl);
	IF left(v_acl, 1) <> '/' THEN
		v_acl := '/sys/acls/' || v_acl;
	END IF;
	IF length(v_acl) > 4000 THEN
		RAISE EXCEPTION 'ORA-24244: ACL name exceeds maximum length'
			USING ERRCODE = '22023';
	END IF;
	RETURN v_acl;
END;
$func$;

-- Resolve principal to exact pg_roles.oid (or dedicated PUBLIC pseudo-principal).
-- Order of resolution:
--   1. Exact raw role name (preserves quoted case-sensitive and space-padded roles,
--      and keeps a named role like "Public" distinct from the PUBLIC pseudo-principal)
--   2. Exact 'PUBLIC' pseudo-principal (only when no real role matches raw spelling)
--   3. Trimmed exact / lower-case fallback for unquoted Oracle-style identifiers
CREATE FUNCTION sys.ora_net_acl_resolve_principal(
	p_principal text,
	p_allow_public boolean DEFAULT true,
	OUT o_oid oid,
	OUT o_is_public boolean,
	OUT o_name text
)
LANGUAGE plpgsql
STABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_trimmed text;
	v_lower text;
BEGIN
	IF p_principal IS NULL OR length(p_principal) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: invalid principal: cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;

	-- 1. Exact raw role name match (preserves spaces, mixed case, and quoted "Public")
	SELECT r.oid, r.rolname
	INTO o_oid, o_name
	FROM pg_catalog.pg_roles r
	WHERE r.rolname = p_principal;

	IF FOUND THEN
		o_is_public := false;
		RETURN;
	END IF;

	v_trimmed := btrim(p_principal);
	IF length(v_trimmed) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: invalid principal: cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;

	-- 2. Trimmed exact match if spaces were incidental
	IF v_trimmed <> p_principal THEN
		SELECT r.oid, r.rolname
		INTO o_oid, o_name
		FROM pg_catalog.pg_roles r
		WHERE r.rolname = v_trimmed;

		IF FOUND THEN
			o_is_public := false;
			RETURN;
		END IF;
	END IF;

	-- 3. PUBLIC pseudo-principal (distinct from any real role checked above)
	IF p_allow_public AND pg_catalog.upper(v_trimmed COLLATE pg_catalog.U&"C") = 'PUBLIC' THEN
		o_oid := NULL;
		o_is_public := true;
		o_name := 'PUBLIC';
		RETURN;
	END IF;

	-- 4. Lower-case fallback for unquoted Oracle-style uppercase role identifiers
	v_lower := pg_catalog.lower(v_trimmed COLLATE pg_catalog.U&"C");
	IF v_lower <> v_trimmed THEN
		SELECT r.oid, r.rolname
		INTO o_oid, o_name
		FROM pg_catalog.pg_roles r
		WHERE r.rolname = v_lower;

		IF FOUND THEN
			o_is_public := false;
			RETURN;
		END IF;
	END IF;

	RAISE EXCEPTION 'ORA-24244: principal "%" does not exist', p_principal
		USING ERRCODE = '22023';
END;
$func$;

-- Verify effective caller is either a superuser or checking self.
-- When p_target_user is NULL, resolves directly from the caller's exact role OID.
CREATE FUNCTION sys.ora_net_acl_authorize_target(
	p_target_user text,
	OUT o_target_oid oid,
	OUT o_target_name text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_caller text := sys.ora_net_acl_effective_caller();
	v_caller_oid oid;
	v_is_pub boolean;
BEGIN
	SELECT r.oid INTO v_caller_oid
	FROM pg_catalog.pg_roles r
	WHERE r.rolname = v_caller;

	IF p_target_user IS NULL THEN
		IF v_caller_oid IS NULL THEN
			RAISE EXCEPTION 'ORA-24244: effective caller role "%" does not exist', v_caller
				USING ERRCODE = '22023';
		END IF;
		o_target_oid := v_caller_oid;
		o_target_name := v_caller;
		RETURN;
	END IF;

	SELECT o_oid, o_is_public, o_name
	INTO o_target_oid, v_is_pub, o_target_name
	FROM sys.ora_net_acl_resolve_principal(p_target_user, false);

	IF sys.ora_net_acl_is_caller_superuser() THEN
		RETURN;
	END IF;

	IF v_caller_oid IS DISTINCT FROM o_target_oid THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges to check ACL for another user'
			USING ERRCODE = '42501';
	END IF;
END;
$func$;

CREATE FUNCTION sys.ora_net_acl_norm_privilege(p_privilege text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_priv text;
BEGIN
	IF p_privilege IS NULL OR length(btrim(p_privilege)) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: invalid privilege: cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;
	v_priv := pg_catalog.lower(btrim(p_privilege) COLLATE pg_catalog.U&"C");
	IF v_priv NOT IN ('connect', 'resolve', 'http', 'http_proxy', 'jdwp', 'smtp') THEN
		RAISE EXCEPTION 'ORA-24244: invalid network privilege "%"', p_privilege
			USING ERRCODE = '22023';
	END IF;
	RETURN v_priv;
END;
$func$;

-- Normalize host specification:
--   - CIDR subnets are validated and canonicalized via text(cidr)
--   - Bare IPv4/IPv6 literals are canonicalized via host(inet)
--   - Hostnames and wildcards are lower-cased
CREATE FUNCTION sys.ora_net_acl_norm_host(p_host text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text;
	v_cidr cidr;
	v_inet inet;
BEGIN
	IF p_host IS NULL OR length(btrim(p_host)) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: invalid host: cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;
	v_host := pg_catalog.lower(btrim(p_host) COLLATE pg_catalog.U&"C");
	IF length(v_host) > 1000 THEN
		RAISE EXCEPTION 'ORA-24244: host exceeds maximum length'
			USING ERRCODE = '22023';
	END IF;

	-- Canonicalize CIDR if '/' is present
	IF position('/' IN v_host) > 0 THEN
		BEGIN
			v_cidr := v_host::cidr;
			RETURN text(v_cidr);
		EXCEPTION
			WHEN invalid_text_representation THEN
				RAISE EXCEPTION 'ORA-24244: invalid CIDR host specification "%"', p_host
					USING ERRCODE = '22023';
		END;
	END IF;

	-- Validate wildcard host patterns eagerly so malformed patterns (e.g., api.*.example.test)
	-- are rejected at assignment time instead of silently failing to match at runtime.
	IF position('*' IN v_host) > 0 THEN
		IF v_host = '*' THEN
			RETURN v_host;
		ELSIF left(v_host, 2) = '*.' AND length(v_host) > 2 AND position('*' IN substr(v_host, 3)) = 0 THEN
			RETURN v_host;
		ELSIF right(v_host, 2) = '.*' AND v_host ~ '^[0-9]+(\.[0-9]+){0,2}\.\*$' THEN
			DECLARE
				v_oct text;
			BEGIN
				FOREACH v_oct IN ARRAY string_to_array(substr(v_host, 1, length(v_host) - 2), '.') LOOP
					IF length(v_oct) > 3 OR v_oct::integer < 0 OR v_oct::integer > 255 THEN
						RAISE EXCEPTION 'ORA-24244: invalid IPv4 wildcard host pattern "%"', p_host
							USING ERRCODE = '22023';
					END IF;
				END LOOP;
			END;
			RETURN v_host;
		ELSE
			RAISE EXCEPTION 'ORA-24244: invalid wildcard host pattern "%"', p_host
				USING ERRCODE = '22023';
		END IF;
	END IF;

	-- Canonicalize bare IPv4 / IPv6 literals (e.g., 2001:db8:0:0::1 -> 2001:db8::1)
	BEGIN
		v_inet := v_host::inet;
		RETURN host(v_inet);
	EXCEPTION
		WHEN invalid_text_representation THEN
			-- Not an IP literal; keep canonical lower-case hostname
			NULL;
	END;

	RETURN v_host;
END;
$func$;

CREATE FUNCTION sys.ora_net_acl_validate_ports(
	p_lower_port integer,
	p_upper_port integer,
	OUT o_lower integer,
	OUT o_upper integer
)
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	IF p_lower_port IS NULL AND p_upper_port IS NULL THEN
		o_lower := NULL;
		o_upper := NULL;
		RETURN;
	END IF;

	IF p_lower_port IS NULL AND p_upper_port IS NOT NULL THEN
		RAISE EXCEPTION 'ORA-24244: lower_port must be specified when upper_port is specified'
			USING ERRCODE = '22023';
	END IF;

	o_lower := p_lower_port;
	o_upper := COALESCE(p_upper_port, p_lower_port);

	IF o_lower < 1 OR o_lower > 65535 OR o_upper < 1 OR o_upper > 65535 OR o_lower > o_upper THEN
		RAISE EXCEPTION 'ORA-24244: invalid port range (%, %)', p_lower_port, p_upper_port
			USING ERRCODE = '22023';
	END IF;
END;
$func$;

-- Bump per-host private version anchor to serialize host assignment mutations
-- and enforce REPEATABLE READ conflict detection without public advisory locks.
CREATE FUNCTION sys.ora_net_acl_lock_host_version(p_host text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	INSERT INTO sys.network_acl_host_locks (host, version)
	VALUES (p_host, 1)
	ON CONFLICT (host) DO UPDATE
	SET version = sys.network_acl_host_locks.version + 1;
END;
$func$;

-- Bump parent ACL version so concurrent REPEATABLE READ edits/clones cannot
-- use a stale snapshot of v_ref_cnt or resurrect revoked ACEs.
CREATE FUNCTION sys.ora_net_acl_bump_acl_version(p_acl_id bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	UPDATE sys.network_acls
	SET version = version + 1
	WHERE acl_id = p_acl_id;
END;
$func$;

-- Allocate a fresh auto-generated ACL row in a dedicated namespace without
-- colliding with manually created classic ACL names.
CREATE FUNCTION sys.ora_net_acl_alloc_auto_acl(p_description text)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_new_id bigint;
	v_new_name text;
BEGIN
	LOOP
		v_new_id := nextval('sys.network_acls_acl_id_seq');
		v_new_name := '/sys/acls/.auto_net_acl_' || v_new_id::text;
		BEGIN
			INSERT INTO sys.network_acls (acl_id, acl_raw_id, acl_name, description)
			VALUES (v_new_id, sys.ora_net_acl_new_raw_id(v_new_id), v_new_name, p_description);
			RETURN v_new_id;
		EXCEPTION
			WHEN unique_violation THEN
				CONTINUE;
		END;
	END LOOP;
END;
$func$;

-- Reject overlapping distinct bounded port ranges on the same host (inclusive of endpoints).
CREATE FUNCTION sys.ora_net_acl_check_port_overlap(
	p_host text,
	p_lower integer,
	p_upper integer
)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	IF p_lower IS NULL THEN
		RETURN;
	END IF;

	IF EXISTS (
		SELECT 1
		FROM sys.network_acl_host_assignments ha
		WHERE ha.host = p_host
			AND ha.lower_port IS NOT NULL
			AND NOT (ha.lower_port = p_lower AND ha.upper_port = p_upper)
			AND ha.lower_port <= p_upper
			AND ha.upper_port >= p_lower
	) THEN
		RAISE EXCEPTION 'ORA-24244: port range (%, %) overlaps an existing ACL assignment for host "%"',
			p_lower, p_upper, p_host
			USING ERRCODE = '22023';
	END IF;
END;
$func$;

-- Returns a positive specificity score if p_pattern matches p_host, else 0.
-- Unified scale:
--   exact host/IP = 1000
--   CIDR & IPv4 trailing-octet wildcard = 500 + equivalent prefix length (/8..128)
--   domain wildcard = 200 + length(suffix)
--   global '*' = 1
CREATE FUNCTION sys.ora_net_acl_host_match_score(
	p_pattern text,
	p_host text
)
RETURNS integer
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_pat text := pg_catalog.lower(btrim(COALESCE(p_pattern, '')) COLLATE pg_catalog.U&"C");
	v_host text := pg_catalog.lower(btrim(COALESCE(p_host, '')) COLLATE pg_catalog.U&"C");
	v_inet inet;
	v_cidr cidr;
	v_suffix text;
	v_prefix text;
	v_octets integer;
BEGIN
	IF length(v_pat) = 0 OR length(v_host) = 0 THEN
		RETURN 0;
	END IF;

	-- 1. Global wildcard '*'
	IF v_pat = '*' THEN
		RETURN 1;
	END IF;

	-- 2. Exact hostname or canonical IP address match
	IF v_pat = v_host THEN
		RETURN 1000;
	END IF;

	-- 3. CIDR subnet match (e.g., 10.0.0.0/8, 192.168.1.0/24, ::1/128)
	IF position('/' IN v_pat) > 0 THEN
		BEGIN
			v_cidr := v_pat::cidr;
			v_inet := v_host::inet;
			IF v_inet <<= v_cidr THEN
				RETURN 500 + masklen(v_cidr);
			END IF;
		EXCEPTION
			WHEN invalid_text_representation THEN
				RETURN 0;
		END;
		RETURN 0;
	END IF;

	-- 4. IPv4 trailing octet wildcard (e.g., 10.* -> /8, 192.168.* -> /16, 192.168.1.* -> /24)
	--    Ranked on the exact same prefix-length scale as CIDR.
	IF right(v_pat, 2) = '.*' AND v_pat ~ '^[0-9]+(\.[0-9]+){0,2}\.\*$' THEN
		BEGIN
			v_inet := v_host::inet;
		EXCEPTION
			WHEN invalid_text_representation THEN
				RETURN 0;
		END;
		IF family(v_inet) <> 4 THEN
			RETURN 0;
		END IF;
		v_prefix := substr(v_pat, 1, length(v_pat) - 1); -- e.g. '192.168.1.'
		IF left(host(v_inet), length(v_prefix)) = v_prefix THEN
			v_octets := length(v_prefix) - length(replace(v_prefix, '.', ''));
			RETURN 500 + (v_octets * 8);
		END IF;
		RETURN 0;
	END IF;

	-- 5. Domain wildcard (e.g., *.example.com matches a.example.com, not example.com)
	IF left(v_pat, 2) = '*.' THEN
		v_suffix := substr(v_pat, 2); -- '.example.com'
		IF length(v_host) > length(v_suffix) AND right(v_host, length(v_suffix)) = v_suffix THEN
			RETURN 200 + length(v_suffix);
		END IF;
		RETURN 0;
	END IF;

	RETURN 0;
END;
$func$;

-- Check whether an ACE principal (by exact OID or PUBLIC) applies to target role OID.
CREATE FUNCTION sys.ora_net_acl_principal_oid_matches(
	p_user_oid oid,
	p_prin_oid oid,
	p_is_public boolean,
	p_invert boolean DEFAULT false
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_match boolean := false;
BEGIN
	IF p_user_oid IS NULL THEN
		RETURN false;
	END IF;

	IF COALESCE(p_is_public, false) THEN
		v_match := true;
	ELSIF p_prin_oid IS NOT NULL THEN
		IF p_user_oid = p_prin_oid THEN
			v_match := true;
		ELSIF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE oid = p_prin_oid) THEN
			-- Use USAGE (not MEMBER) so NOINHERIT restricted memberships do not silently bypass ACLs
			v_match := pg_catalog.pg_has_role(p_user_oid, p_prin_oid, 'USAGE');
		END IF;
	END IF;

	IF COALESCE(p_invert, false) THEN
		RETURN NOT v_match;
	END IF;
	RETURN v_match;
END;
$func$;

-- Evaluate a single ACL by acl_id for (user_oid, privilege).
-- Stops at the FIRST active ACE in position order that decides the requested
-- privilege (grant or deny), so ADD_PRIVILEGE position governs precedence.
-- Implied grants: 'connect' implies 'resolve'; 'http' implies 'connect'/'resolve'.
CREATE FUNCTION sys.ora_net_acl_eval_aclid(
	p_acl_id bigint,
	p_user_oid oid,
	p_privilege text
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_priv text := sys.ora_net_acl_norm_privilege(p_privilege);
	v_now timestamptz := clock_timestamp();
	v_rec record;
	v_applies boolean;
BEGIN
	FOR v_rec IN
		SELECT principal_oid, is_public, is_grant, privilege, invert
		FROM sys.network_acl_privileges
		WHERE acl_id = p_acl_id
			AND (start_date IS NULL OR start_date <= v_now)
			AND (end_date IS NULL OR end_date >= v_now)
		ORDER BY position ASC, priv_id ASC
	LOOP
		IF NOT sys.ora_net_acl_principal_oid_matches(
			p_user_oid, v_rec.principal_oid, v_rec.is_public, v_rec.invert
		) THEN
			CONTINUE;
		END IF;

		IF v_rec.is_grant THEN
			v_applies := (v_rec.privilege = v_priv)
				OR (v_priv = 'resolve' AND v_rec.privilege IN ('connect', 'http'))
				OR (v_priv = 'connect' AND v_rec.privilege = 'http');
		ELSE
			v_applies := (v_rec.privilege = v_priv);
		END IF;

		IF v_applies THEN
			RETURN CASE WHEN v_rec.is_grant THEN 1 ELSE 0 END;
		END IF;
	END LOOP;

	RETURN NULL;
END;
$func$;

-- Clone an existing ACL and repoint a single host assignment when an ACL is shared.
CREATE FUNCTION sys.ora_net_acl_cow_if_shared(
	p_acl_id bigint,
	p_assign_id bigint,
	p_host text
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_ref_cnt bigint;
	v_new_id bigint;
BEGIN
	-- Bump parent ACL version first so any REPEATABLE READ transaction with a stale
	-- snapshot (missing a newly added binding or a revoked ACE) aborts with 40001.
	PERFORM sys.ora_net_acl_bump_acl_version(p_acl_id);

	SELECT count(*) INTO v_ref_cnt
	FROM sys.network_acl_host_assignments
	WHERE acl_id = p_acl_id;

	IF v_ref_cnt <= 1 THEN
		RETURN p_acl_id;
	END IF;

	v_new_id := sys.ora_net_acl_alloc_auto_acl('Cloned host ACL for ' || p_host);

	PERFORM pg_catalog.set_config('ivorysql_ora.net_acl_live_clone', 'on', true);
	BEGIN
		INSERT INTO sys.network_acl_privileges (
			acl_id, principal_oid, is_public, principal_name,
			is_grant, privilege, start_date, end_date, position, invert
		)
		SELECT
			v_new_id,
			p.principal_oid,
			p.is_public,
			CASE
				WHEN p.is_public THEN 'PUBLIC'
				ELSE COALESCE(
					(SELECT r.rolname FROM pg_catalog.pg_roles r WHERE r.oid = p.principal_oid),
					p.principal_name
				)
			END,
			p.is_grant, p.privilege, p.start_date, p.end_date, p.position, p.invert
		FROM sys.network_acl_privileges p
		WHERE p.acl_id = p_acl_id
		ORDER BY p.position ASC, p.priv_id ASC;
	EXCEPTION
		WHEN OTHERS THEN
			PERFORM pg_catalog.set_config('ivorysql_ora.net_acl_live_clone', 'off', true);
			RAISE;
	END;
	PERFORM pg_catalog.set_config('ivorysql_ora.net_acl_live_clone', 'off', true);

	UPDATE sys.network_acl_host_assignments
	SET acl_id = v_new_id
	WHERE assign_id = p_assign_id;

	RETURN v_new_id;
END;
$func$;

-- Internal helper: insert/update a privilege row on a locked acl_id.
-- Preserves existing ACE start_date, end_date, and position when another
-- privilege already exists for the same (acl_id, principal, is_grant, invert).
-- Rejects explicit p_position when the ACE already exists (Oracle 19c semantics).
CREATE FUNCTION sys.ora_net_acl_upsert_priv_locked(
	p_acl_id bigint,
	p_prin_oid oid,
	p_is_public boolean,
	p_prin_name text,
	p_is_grant boolean,
	p_priv text,
	p_position bigint,
	p_start_date timestamptz,
	p_end_date timestamptz,
	p_invert boolean DEFAULT false
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_existing record;
	v_pos bigint;
	v_start timestamptz;
	v_end timestamptz;
BEGIN
	SELECT position, start_date, end_date
	INTO v_existing
	FROM sys.network_acl_privileges
	WHERE acl_id = p_acl_id
		AND principal_oid IS NOT DISTINCT FROM p_prin_oid
		AND is_public = p_is_public
		AND is_grant = p_is_grant
		AND invert = COALESCE(p_invert, false)
	ORDER BY position ASC, priv_id ASC
	LIMIT 1;

	IF FOUND THEN
		IF p_position IS NOT NULL THEN
			RAISE EXCEPTION 'ORA-24244: position cannot be specified when modifying an existing ACE'
				USING ERRCODE = '22023';
		END IF;
		v_pos := v_existing.position;
		v_start := v_existing.start_date;
		v_end := v_existing.end_date;
	ELSE
		v_start := p_start_date;
		v_end := p_end_date;
		IF p_position IS NULL THEN
			SELECT COALESCE(MAX(position), 0)::bigint + 1 INTO v_pos
			FROM sys.network_acl_privileges
			WHERE acl_id = p_acl_id;
		ELSE
			v_pos := p_position;
			UPDATE sys.network_acl_privileges
			SET position = position + 1
			WHERE acl_id = p_acl_id AND position >= v_pos;
		END IF;
	END IF;

	INSERT INTO sys.network_acl_privileges (
		acl_id, principal_oid, is_public, principal_name,
		is_grant, privilege, start_date, end_date, position, invert
	)
	VALUES (
		p_acl_id, p_prin_oid, p_is_public, p_prin_name,
		p_is_grant, p_priv, v_start, v_end, v_pos, COALESCE(p_invert, false)
	)
	ON CONFLICT (acl_id, principal_oid, is_public, privilege, is_grant, invert)
	DO NOTHING;
END;
$func$;

-- -------------------------------------------------------------------------
-- 3. Core Administration & Query Functions
-- -------------------------------------------------------------------------

CREATE FUNCTION sys.ora_dbms_network_acl_create_acl(
	p_acl text,
	p_description text,
	p_principal text,
	p_is_grant boolean,
	p_privilege text,
	p_start_date timestamptz DEFAULT NULL,
	p_end_date timestamptz DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text;
	v_prin_oid oid;
	v_is_public boolean;
	v_prin_name text;
	v_priv text;
	v_acl_id bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	SELECT o_oid, o_is_public, o_name
	INTO v_prin_oid, v_is_public, v_prin_name
	FROM sys.ora_net_acl_resolve_principal(p_principal, true);
	v_priv := sys.ora_net_acl_norm_privilege(p_privilege);

	IF p_is_grant IS NULL THEN
		RAISE EXCEPTION 'ORA-24244: is_grant cannot be NULL'
			USING ERRCODE = '22023';
	END IF;
	IF p_start_date IS NOT NULL AND p_end_date IS NOT NULL AND p_start_date > p_end_date THEN
		RAISE EXCEPTION 'ORA-24244: start_date cannot be later than end_date'
			USING ERRCODE = '22023';
	END IF;

	IF EXISTS (SELECT 1 FROM sys.network_acls WHERE acl_name = v_acl) THEN
		RAISE EXCEPTION 'ORA-46212: ACL "%" already exists', v_acl
			USING ERRCODE = '23505';
	END IF;

	v_acl_id := nextval('sys.network_acls_acl_id_seq');
	INSERT INTO sys.network_acls (acl_id, acl_raw_id, acl_name, description)
	VALUES (v_acl_id, sys.ora_net_acl_new_raw_id(v_acl_id), v_acl, p_description);

	INSERT INTO sys.network_acl_privileges (
		acl_id, principal_oid, is_public, principal_name,
		is_grant, privilege, start_date, end_date, position
	)
	VALUES (
		v_acl_id, v_prin_oid, v_is_public, v_prin_name,
		p_is_grant, v_priv, p_start_date, p_end_date, 1
	);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_drop_acl(
	p_acl text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();
	v_acl := sys.ora_net_acl_norm_acl(p_acl);

	DELETE FROM sys.network_acls WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_add_privilege(
	p_acl text,
	p_principal text,
	p_is_grant boolean,
	p_privilege text,
	p_position integer DEFAULT NULL,
	p_start_date timestamptz DEFAULT NULL,
	p_end_date timestamptz DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text;
	v_prin_oid oid;
	v_is_public boolean;
	v_prin_name text;
	v_priv text;
	v_acl_id bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	SELECT o_oid, o_is_public, o_name
	INTO v_prin_oid, v_is_public, v_prin_name
	FROM sys.ora_net_acl_resolve_principal(p_principal, true);
	v_priv := sys.ora_net_acl_norm_privilege(p_privilege);

	IF p_is_grant IS NULL THEN
		RAISE EXCEPTION 'ORA-24244: is_grant cannot be NULL'
			USING ERRCODE = '22023';
	END IF;
	IF p_start_date IS NOT NULL AND p_end_date IS NOT NULL AND p_start_date > p_end_date THEN
		RAISE EXCEPTION 'ORA-24244: start_date cannot be later than end_date'
			USING ERRCODE = '22023';
	END IF;
	IF p_position IS NOT NULL AND p_position < 1 THEN
		RAISE EXCEPTION 'ORA-24244: position must be >= 1'
			USING ERRCODE = '22023';
	END IF;

	SELECT acl_id INTO v_acl_id
	FROM sys.network_acls
	WHERE acl_name = v_acl
	FOR UPDATE;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	PERFORM sys.ora_net_acl_bump_acl_version(v_acl_id);

	PERFORM sys.ora_net_acl_upsert_priv_locked(
		v_acl_id, v_prin_oid, v_is_public, v_prin_name,
		p_is_grant, v_priv, p_position::bigint, p_start_date, p_end_date, false
	);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_delete_privilege(
	p_acl text,
	p_principal text,
	p_is_grant boolean DEFAULT NULL,
	p_privilege text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text;
	v_prin_oid oid;
	v_is_public boolean;
	v_prin_name text;
	v_priv text := NULL;
	v_acl_id bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	SELECT o_oid, o_is_public, o_name
	INTO v_prin_oid, v_is_public, v_prin_name
	FROM sys.ora_net_acl_resolve_principal(p_principal, true);
	-- Reject blank non-NULL selector rather than treating it as a wildcard
	IF p_privilege IS NOT NULL THEN
		v_priv := sys.ora_net_acl_norm_privilege(p_privilege);
	END IF;

	SELECT acl_id INTO v_acl_id
	FROM sys.network_acls
	WHERE acl_name = v_acl
	FOR UPDATE;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	PERFORM sys.ora_net_acl_bump_acl_version(v_acl_id);

	DELETE FROM sys.network_acl_privileges
	WHERE acl_id = v_acl_id
		AND principal_oid IS NOT DISTINCT FROM v_prin_oid
		AND is_public = v_is_public
		AND (p_is_grant IS NULL OR is_grant = p_is_grant)
		AND (v_priv IS NULL OR privilege = v_priv);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_assign_acl(
	p_acl text,
	p_host text,
	p_lower_port integer DEFAULT NULL,
	p_upper_port integer DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text;
	v_host text;
	v_acl_id bigint;
	v_old_acl_id bigint;
	v_lower integer;
	v_upper integer;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	v_host := sys.ora_net_acl_norm_host(p_host);
	SELECT o_lower, o_upper INTO v_lower, v_upper
	FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);

	PERFORM sys.ora_net_acl_lock_host_version(v_host);

	SELECT acl_id INTO v_acl_id
	FROM sys.network_acls
	WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	SELECT acl_id INTO v_old_acl_id
	FROM sys.network_acl_host_assignments
	WHERE host = v_host
		AND lower_port IS NOT DISTINCT FROM v_lower
		AND upper_port IS NOT DISTINCT FROM v_upper;

	-- Lock parent ACL(s) in deterministic acl_id order before modifying assignment,
	-- and bump version on both old and new parent ACLs so REPEATABLE READ edits retry.
	IF v_old_acl_id IS NOT NULL AND v_old_acl_id <> v_acl_id THEN
		PERFORM 1
		FROM sys.network_acls
		WHERE acl_id IN (v_old_acl_id, v_acl_id)
		ORDER BY acl_id ASC
		FOR UPDATE;
		IF NOT EXISTS (SELECT 1 FROM sys.network_acls WHERE acl_id = v_acl_id) THEN
			RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
				USING ERRCODE = '02000';
		END IF;
		PERFORM sys.ora_net_acl_bump_acl_version(v_old_acl_id);
		PERFORM sys.ora_net_acl_bump_acl_version(v_acl_id);
	ELSE
		PERFORM 1 FROM sys.network_acls WHERE acl_id = v_acl_id FOR UPDATE;
		IF NOT FOUND THEN
			RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
				USING ERRCODE = '02000';
		END IF;
		PERFORM sys.ora_net_acl_bump_acl_version(v_acl_id);
	END IF;

	PERFORM sys.ora_net_acl_check_port_overlap(v_host, v_lower, v_upper);

	INSERT INTO sys.network_acl_host_assignments (acl_id, host, lower_port, upper_port)
	VALUES (v_acl_id, v_host, v_lower, v_upper)
	ON CONFLICT (host, lower_port, upper_port)
	DO UPDATE SET acl_id = EXCLUDED.acl_id;
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_unassign_acl(
	p_acl text DEFAULT NULL,
	p_host text DEFAULT NULL,
	p_lower_port integer DEFAULT NULL,
	p_upper_port integer DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text := NULL;
	v_acl_id bigint := NULL;
	v_host text := NULL;
	v_lower integer := NULL;
	v_upper integer := NULL;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	-- Reject blank non-NULL selectors rather than treating them as wildcards
	IF p_acl IS NOT NULL THEN
		v_acl := sys.ora_net_acl_norm_acl(p_acl);
		SELECT acl_id INTO v_acl_id
		FROM sys.network_acls
		WHERE acl_name = v_acl;
		IF NOT FOUND THEN
			RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
				USING ERRCODE = '02000';
		END IF;
	END IF;

	IF p_host IS NOT NULL THEN
		v_host := sys.ora_net_acl_norm_host(p_host);
		PERFORM sys.ora_net_acl_lock_host_version(v_host);
	END IF;

	IF p_lower_port IS NOT NULL OR p_upper_port IS NOT NULL THEN
		SELECT o_lower, o_upper INTO v_lower, v_upper
		FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);
	END IF;

	-- Lock and version all affected parent ACLs in deterministic acl_id order
	-- before removing their host assignments (parent-before-assignment order).
	UPDATE sys.network_acls
	SET version = version + 1
	WHERE acl_id IN (
		SELECT acl_id
		FROM sys.network_acls
		WHERE acl_id IN (
			SELECT DISTINCT ha.acl_id
			FROM sys.network_acl_host_assignments ha
			WHERE (v_acl_id IS NULL OR ha.acl_id = v_acl_id)
				AND (v_host IS NULL OR ha.host = v_host)
				AND (v_lower IS NULL OR ha.lower_port = v_lower)
				AND (v_upper IS NULL OR ha.upper_port = v_upper)
		)
		ORDER BY acl_id ASC
		FOR UPDATE
	);

	DELETE FROM sys.network_acl_host_assignments
	WHERE (v_acl_id IS NULL OR acl_id = v_acl_id)
		AND (v_host IS NULL OR host = v_host)
		AND (v_lower IS NULL OR lower_port = v_lower)
		AND (v_upper IS NULL OR upper_port = v_upper);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_append_host_ace_arr(
	p_host text,
	p_lower_port integer,
	p_upper_port integer,
	p_principal text,
	p_is_grant boolean,
	p_privileges text[],
	p_start_date timestamptz DEFAULT NULL,
	p_end_date timestamptz DEFAULT NULL,
	p_invert boolean DEFAULT false
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text;
	v_prin_oid oid;
	v_is_public boolean;
	v_prin_name text;
	v_lower integer;
	v_upper integer;
	v_priv_raw text;
	v_priv_list text[] := ARRAY[]::text[];
	v_priv text;
	v_assign_id bigint;
	v_acl_id bigint;
	v_new_id bigint;
	v_new_name text;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_host := sys.ora_net_acl_norm_host(p_host);
	SELECT o_oid, o_is_public, o_name
	INTO v_prin_oid, v_is_public, v_prin_name
	FROM sys.ora_net_acl_resolve_principal(p_principal, true);

	IF p_is_grant IS NULL THEN
		RAISE EXCEPTION 'ORA-24244: is_grant cannot be NULL'
			USING ERRCODE = '22023';
	END IF;
	IF p_start_date IS NOT NULL AND p_end_date IS NOT NULL AND p_start_date > p_end_date THEN
		RAISE EXCEPTION 'ORA-24244: start_date cannot be later than end_date'
			USING ERRCODE = '22023';
	END IF;
	IF p_privileges IS NULL OR COALESCE(array_length(p_privileges, 1), 0) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: privilege list cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;

	SELECT o_lower, o_upper INTO v_lower, v_upper
	FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);

	FOREACH v_priv_raw IN ARRAY p_privileges LOOP
		v_priv := sys.ora_net_acl_norm_privilege(v_priv_raw);
		IF v_priv = 'resolve' AND v_lower IS NOT NULL THEN
			RAISE EXCEPTION 'ORA-24244: resolve privilege cannot be assigned with a port range'
				USING ERRCODE = '22023';
		END IF;
		v_priv_list := array_append(v_priv_list, v_priv);
	END LOOP;

	PERFORM sys.ora_net_acl_lock_host_version(v_host);

	-- Lock parent ACL before host assignment (same order as DROP_ACL to prevent deadlocks),
	-- and retry if concurrent remove_empty_acl or DROP_ACL removes the ACL row.
	LOOP
		SELECT ha.assign_id, ha.acl_id
		INTO v_assign_id, v_acl_id
		FROM sys.network_acl_host_assignments ha
		WHERE ha.host = v_host
			AND ha.lower_port IS NOT DISTINCT FROM v_lower
			AND ha.upper_port IS NOT DISTINCT FROM v_upper;

		IF NOT FOUND THEN
			PERFORM sys.ora_net_acl_check_port_overlap(v_host, v_lower, v_upper);

			v_new_id := sys.ora_net_acl_alloc_auto_acl('Auto-created host ACL for ' || v_host);

			INSERT INTO sys.network_acl_host_assignments (acl_id, host, lower_port, upper_port)
			VALUES (v_new_id, v_host, v_lower, v_upper)
			ON CONFLICT (host, lower_port, upper_port) DO NOTHING
			RETURNING assign_id, acl_id INTO v_assign_id, v_acl_id;

			IF NOT FOUND THEN
				DELETE FROM sys.network_acls WHERE acl_id = v_new_id;
				CONTINUE;
			END IF;
		END IF;

		-- Lock parent ACL first, then re-verify and lock the assignment row
		PERFORM 1 FROM sys.network_acls WHERE acl_id = v_acl_id FOR UPDATE;
		IF NOT FOUND THEN
			CONTINUE;
		END IF;

		PERFORM 1
		FROM sys.network_acl_host_assignments
		WHERE assign_id = v_assign_id AND acl_id = v_acl_id
		FOR UPDATE;
		IF NOT FOUND THEN
			CONTINUE;
		END IF;

		-- Skip copy-on-write if every requested privilege is already present on this ACL
		IF NOT EXISTS (
			SELECT 1
			FROM unnest(v_priv_list) AS req_priv
			WHERE NOT EXISTS (
				SELECT 1
				FROM sys.network_acl_privileges p
				WHERE p.acl_id = v_acl_id
					AND p.principal_oid IS NOT DISTINCT FROM v_prin_oid
					AND p.is_public = v_is_public
					AND p.is_grant = p_is_grant
					AND p.privilege = req_priv
					AND p.invert = COALESCE(p_invert, false)
			)
		) THEN
			RETURN;
		END IF;

		-- Copy-on-write if this ACL is shared with another host/port assignment
		v_acl_id := sys.ora_net_acl_cow_if_shared(v_acl_id, v_assign_id, v_host);
		EXIT;
	END LOOP;

	FOREACH v_priv IN ARRAY v_priv_list LOOP
		PERFORM sys.ora_net_acl_upsert_priv_locked(
			v_acl_id, v_prin_oid, v_is_public, v_prin_name,
			p_is_grant, v_priv, NULL, p_start_date, p_end_date, COALESCE(p_invert, false)
		);
	END LOOP;
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_remove_host_ace_arr(
	p_host text,
	p_lower_port integer,
	p_upper_port integer,
	p_principal text,
	p_is_grant boolean DEFAULT NULL,
	p_privileges text[] DEFAULT NULL,
	p_remove_empty_acl boolean DEFAULT false,
	p_invert boolean DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text;
	v_prin_oid oid;
	v_is_public boolean;
	v_prin_name text;
	v_priv_raw text;
	v_priv_list text[] := NULL;
	v_lower integer;
	v_upper integer;
	v_assign_id bigint;
	v_acl_id bigint;
	v_cnt bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_host := sys.ora_net_acl_norm_host(p_host);
	SELECT o_oid, o_is_public, o_name
	INTO v_prin_oid, v_is_public, v_prin_name
	FROM sys.ora_net_acl_resolve_principal(p_principal, true);

	IF p_privileges IS NOT NULL THEN
		IF COALESCE(array_length(p_privileges, 1), 0) = 0 THEN
			RAISE EXCEPTION 'ORA-24244: privilege list cannot be empty'
				USING ERRCODE = '22023';
		END IF;
		v_priv_list := ARRAY[]::text[];
		FOREACH v_priv_raw IN ARRAY p_privileges LOOP
			v_priv_list := array_append(v_priv_list, sys.ora_net_acl_norm_privilege(v_priv_raw));
		END LOOP;
	END IF;

	SELECT o_lower, o_upper INTO v_lower, v_upper
	FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);

	PERFORM sys.ora_net_acl_lock_host_version(v_host);

	-- Lock parent ACL before host assignment (same order as DROP_ACL to prevent deadlocks)
	LOOP
		SELECT ha.assign_id, ha.acl_id
		INTO v_assign_id, v_acl_id
		FROM sys.network_acl_host_assignments ha
		WHERE ha.host = v_host
			AND ha.lower_port IS NOT DISTINCT FROM v_lower
			AND ha.upper_port IS NOT DISTINCT FROM v_upper;

		IF NOT FOUND THEN
			RETURN;
		END IF;

		PERFORM 1 FROM sys.network_acls WHERE acl_id = v_acl_id FOR UPDATE;
		IF NOT FOUND THEN
			CONTINUE;
		END IF;

		PERFORM 1
		FROM sys.network_acl_host_assignments
		WHERE assign_id = v_assign_id AND acl_id = v_acl_id
		FOR UPDATE;
		IF NOT FOUND THEN
			CONTINUE;
		END IF;
		EXIT;
	END LOOP;

	-- Keep shared ACL binding unchanged when no ACE matches and no empty-ACL cleanup applies
	IF NOT EXISTS (
		SELECT 1
		FROM sys.network_acl_privileges
		WHERE acl_id = v_acl_id
			AND principal_oid IS NOT DISTINCT FROM v_prin_oid
			AND is_public = v_is_public
			AND (p_is_grant IS NULL OR is_grant = p_is_grant)
			AND (v_priv_list IS NULL OR privilege = ANY(v_priv_list))
			AND (p_invert IS NULL OR invert = p_invert)
	) THEN
		IF COALESCE(p_remove_empty_acl, false) THEN
			SELECT count(*) INTO v_cnt
			FROM sys.network_acl_privileges
			WHERE acl_id = v_acl_id;

			IF v_cnt = 0 THEN
				v_acl_id := sys.ora_net_acl_cow_if_shared(v_acl_id, v_assign_id, v_host);
				DELETE FROM sys.network_acls WHERE acl_id = v_acl_id;
			END IF;
		END IF;
		RETURN;
	END IF;

	-- Copy-on-write if shared so other hosts using the same ACL are unaffected
	v_acl_id := sys.ora_net_acl_cow_if_shared(v_acl_id, v_assign_id, v_host);

	DELETE FROM sys.network_acl_privileges
	WHERE acl_id = v_acl_id
		AND principal_oid IS NOT DISTINCT FROM v_prin_oid
		AND is_public = v_is_public
		AND (p_is_grant IS NULL OR is_grant = p_is_grant)
		AND (v_priv_list IS NULL OR privilege = ANY(v_priv_list))
		AND (p_invert IS NULL OR invert = p_invert);

	IF COALESCE(p_remove_empty_acl, false) THEN
		SELECT count(*) INTO v_cnt
		FROM sys.network_acl_privileges
		WHERE acl_id = v_acl_id;

		IF v_cnt = 0 THEN
			DELETE FROM sys.network_acls WHERE acl_id = v_acl_id;
		END IF;
	END IF;
END;
$func$;

-- Public-facing SECURITY DEFINER evaluators with unified effective-caller
-- authorization (honors both SET SESSION AUTHORIZATION and SET ROLE).
CREATE FUNCTION sys.ora_dbms_network_acl_check_privilege(
	p_acl text,
	p_user text DEFAULT NULL,
	p_privilege text DEFAULT 'connect'
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text := sys.ora_net_acl_norm_acl(p_acl);
	v_target_oid oid;
	v_target_name text;
	v_acl_id bigint;
BEGIN
	SELECT o_target_oid, o_target_name
	INTO v_target_oid, v_target_name
	FROM sys.ora_net_acl_authorize_target(p_user);

	SELECT acl_id INTO v_acl_id FROM sys.network_acls WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	RETURN sys.ora_net_acl_eval_aclid(v_acl_id, v_target_oid, p_privilege);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_check_privilege_aclid(
	p_aclid bytea,
	p_user text DEFAULT NULL,
	p_privilege text DEFAULT 'connect'
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_target_oid oid;
	v_target_name text;
	v_acl_id bigint;
BEGIN
	SELECT o_target_oid, o_target_name
	INTO v_target_oid, v_target_name
	FROM sys.ora_net_acl_authorize_target(p_user);

	IF p_aclid IS NULL THEN
		RAISE EXCEPTION 'ORA-31001: ACL ID cannot be NULL'
			USING ERRCODE = '02000';
	END IF;

	SELECT acl_id INTO v_acl_id FROM sys.network_acls WHERE acl_raw_id = p_aclid;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: ACL ID "%" not found', encode(p_aclid, 'hex')
			USING ERRCODE = '02000';
	END IF;

	RETURN sys.ora_net_acl_eval_aclid(v_acl_id, v_target_oid, p_privilege);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_check_host(
	p_host text,
	p_port integer DEFAULT NULL,
	p_user text DEFAULT NULL,
	p_privilege text DEFAULT 'connect'
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text := sys.ora_net_acl_norm_host(p_host);
	v_priv text := sys.ora_net_acl_norm_privilege(p_privilege);
	v_target_oid oid;
	v_target_name text;
	v_rec record;
BEGIN
	SELECT o_target_oid, o_target_name
	INTO v_target_oid, v_target_name
	FROM sys.ora_net_acl_authorize_target(p_user);

	IF p_port IS NOT NULL AND (p_port < 1 OR p_port > 65535) THEN
		RAISE EXCEPTION 'ORA-24244: invalid port %', p_port
			USING ERRCODE = '22023';
	END IF;

	-- Select highest-precedence host assignment:
	--   - For 'resolve', port-scoped assignments are always excluded (Oracle rule)
	--   - For other privileges with p_port IS NULL, only host-wide ACLs apply
	--   - For other privileges with concrete p_port, narrower bounded port ranges
	--     take precedence over host-wide (NULL) assignments at equal host score.
	FOR v_rec IN
		SELECT
			ha.acl_id,
			sys.ora_net_acl_host_match_score(ha.host, v_host) AS score,
			CASE WHEN ha.lower_port IS NOT NULL THEN 1 ELSE 0 END AS has_port,
			COALESCE(ha.upper_port - ha.lower_port, 65536) AS port_span
		FROM sys.network_acl_host_assignments ha
		WHERE sys.ora_net_acl_host_match_score(ha.host, v_host) > 0
			AND (
				(v_priv = 'resolve' AND ha.lower_port IS NULL)
				OR (v_priv <> 'resolve' AND p_port IS NULL AND ha.lower_port IS NULL)
				OR (v_priv <> 'resolve' AND p_port IS NOT NULL AND (
					ha.lower_port IS NULL
					OR (p_port BETWEEN ha.lower_port AND ha.upper_port)
				))
			)
		ORDER BY score DESC, has_port DESC, port_span ASC, ha.assign_id ASC
	LOOP
		RETURN sys.ora_net_acl_eval_aclid(v_rec.acl_id, v_target_oid, v_priv);
	END LOOP;

	RETURN NULL;
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_enforce_host(
	p_host text,
	p_port integer DEFAULT NULL,
	p_user text DEFAULT NULL,
	p_privilege text DEFAULT 'connect'
)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_allowed integer;
BEGIN
	v_allowed := sys.ora_dbms_network_acl_check_host(p_host, p_port, p_user, p_privilege);
	IF v_allowed IS DISTINCT FROM 1 THEN
		RAISE EXCEPTION 'ORA-24247: network access denied by access control list (ACL)'
			USING ERRCODE = '42501';
	END IF;
END;
$func$;

-- Returns one effective decision row ('GRANTED' or 'DENIED') per
-- (host, lower_port, upper_port, privilege) for the effective caller role.
CREATE FUNCTION sys.ora_net_acl_effective_privs_for_caller()
RETURNS TABLE (
	host		text,
	lower_port	integer,
	upper_port	integer,
	privilege	text,
	status		text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_user_oid oid;
BEGIN
	SELECT r.oid INTO v_user_oid
	FROM pg_catalog.pg_roles r
	WHERE r.rolname = sys.ora_net_acl_effective_caller();

	IF v_user_oid IS NULL THEN
		RETURN;
	END IF;

	RETURN QUERY
	WITH privs(priv) AS (
		VALUES ('connect'), ('resolve'), ('http'), ('http_proxy'), ('jdwp'), ('smtp')
	),
	evaluated AS MATERIALIZED (
		SELECT
			ha.host,
			ha.lower_port,
			ha.upper_port,
			pr.priv AS privilege,
			sys.ora_net_acl_eval_aclid(ha.acl_id, v_user_oid, pr.priv) AS decision
		FROM sys.network_acl_host_assignments ha
		CROSS JOIN privs pr
		WHERE NOT (pr.priv = 'resolve' AND ha.lower_port IS NOT NULL)
	)
	SELECT
		e.host,
		e.lower_port,
		e.upper_port,
		e.privilege,
		CASE WHEN e.decision = 1 THEN 'GRANTED' ELSE 'DENIED' END AS status
	FROM evaluated e
	WHERE e.decision IS NOT NULL;
END;
$func$;

-- Lock down internal helper privileges
REVOKE ALL ON FUNCTION sys.ora_net_acl_require_admin() FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_authorize_target(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_eval_aclid(bigint, oid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_lock_host_version(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_bump_acl_version(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_alloc_auto_acl(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_check_port_overlap(text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_cow_if_shared(bigint, bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_upsert_priv_locked(bigint, oid, boolean, text, boolean, text, bigint, timestamptz, timestamptz, boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_create_acl(text, text, text, boolean, text, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_drop_acl(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_add_privilege(text, text, boolean, text, integer, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_delete_privilege(text, text, boolean, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_assign_acl(text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_unassign_acl(text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_append_host_ace_arr(text, integer, integer, text, boolean, text[], timestamptz, timestamptz, boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_remove_host_ace_arr(text, integer, integer, text, boolean, text[], boolean, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION sys.ora_net_acl_effective_privs_for_caller() TO PUBLIC;
GRANT EXECUTE ON FUNCTION sys.ora_dbms_network_acl_check_privilege(text, text, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION sys.ora_dbms_network_acl_check_privilege_aclid(bytea, text, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION sys.ora_dbms_network_acl_check_host(text, integer, text, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION sys.ora_dbms_network_acl_enforce_host(text, integer, text, text) TO PUBLIC;

-- -------------------------------------------------------------------------
-- 4. Data Dictionary Views
-- -------------------------------------------------------------------------

CREATE VIEW sys.dba_network_acls AS
SELECT
	ha.host,
	ha.lower_port,
	ha.upper_port,
	a.acl_name AS acl,
	a.acl_raw_id AS aclid
FROM sys.network_acl_host_assignments ha
JOIN sys.network_acls a ON a.acl_id = ha.acl_id;

CREATE VIEW sys.dba_network_acl_privileges AS
SELECT
	a.acl_name AS acl,
	a.acl_raw_id AS aclid,
	p.principal_name AS principal,
	p.privilege,
	CASE WHEN p.is_grant THEN 'true' ELSE 'false' END AS is_grant,
	CASE WHEN p.invert THEN 'true' ELSE 'false' END AS invert,
	p.start_date,
	p.end_date
FROM sys.network_acl_privileges p
JOIN sys.network_acls a ON a.acl_id = p.acl_id;

-- Returns one effective decision row ('GRANTED' or 'DENIED') per
-- (host, lower_port, upper_port, privilege) for effective current_user.
CREATE VIEW sys.user_network_acl_privileges AS
SELECT
	host,
	lower_port,
	upper_port,
	privilege,
	status
FROM sys.ora_net_acl_effective_privs_for_caller();

REVOKE ALL ON sys.dba_network_acls FROM PUBLIC;
REVOKE ALL ON sys.dba_network_acl_privileges FROM PUBLIC;
GRANT SELECT ON sys.user_network_acl_privileges TO PUBLIC;

-- -------------------------------------------------------------------------
-- 5. Oracle-Compatible DBMS_NETWORK_ACL_ADMIN Package
-- -------------------------------------------------------------------------

CREATE OR REPLACE PACKAGE dbms_network_acl_admin AUTHID CURRENT_USER IS

	-- Classic 11g ACL management API
	PROCEDURE create_acl(
		acl			IN VARCHAR2,
		description	IN VARCHAR2,
		principal	IN VARCHAR2,
		is_grant	IN BOOLEAN,
		privilege	IN VARCHAR2,
		start_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL,
		end_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL
	);

	PROCEDURE drop_acl(
		acl			IN VARCHAR2
	);

	PROCEDURE add_privilege(
		acl			IN VARCHAR2,
		principal	IN VARCHAR2,
		is_grant	IN BOOLEAN,
		privilege	IN VARCHAR2,
		position	IN INTEGER DEFAULT NULL,
		start_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL,
		end_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL
	);

	PROCEDURE delete_privilege(
		acl			IN VARCHAR2,
		principal	IN VARCHAR2,
		is_grant	IN BOOLEAN DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE assign_acl(
		acl			IN VARCHAR2,
		host		IN VARCHAR2,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL
	);

	PROCEDURE unassign_acl(
		acl			IN VARCHAR2 DEFAULT NULL,
		host		IN VARCHAR2 DEFAULT NULL,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL
	);

	-- Modern 12c+ host ACE API (accepts Oracle-compatible ace record)
	PROCEDURE append_host_ace(
		host		IN VARCHAR2,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL,
		ace			IN sys.xs_ace_type DEFAULT NULL
	);

	PROCEDURE remove_host_ace(
		host				IN VARCHAR2,
		lower_port			IN INTEGER DEFAULT NULL,
		upper_port			IN INTEGER DEFAULT NULL,
		ace					IN sys.xs_ace_type DEFAULT NULL,
		remove_empty_acl	IN BOOLEAN DEFAULT FALSE
	);

	-- Scalar convenience overloads for host ACE management
	PROCEDURE append_host_ace(
		host		IN VARCHAR2,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL,
		principal	IN VARCHAR2 DEFAULT NULL,
		is_grant	IN BOOLEAN DEFAULT TRUE,
		privilege	IN VARCHAR2 DEFAULT NULL,
		start_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL,
		end_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL
	);

	PROCEDURE remove_host_ace(
		host				IN VARCHAR2,
		lower_port			IN INTEGER DEFAULT NULL,
		upper_port			IN INTEGER DEFAULT NULL,
		principal			IN VARCHAR2 DEFAULT NULL,
		is_grant			IN BOOLEAN DEFAULT NULL,
		privilege			IN VARCHAR2 DEFAULT NULL,
		remove_empty_acl	IN BOOLEAN DEFAULT FALSE
	);

	-- Privilege evaluation API (Oracle signature: user optional, aclid RAW)
	FUNCTION check_privilege(
		acl			IN VARCHAR2,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER;

	FUNCTION check_privilege_aclid(
		aclid		IN RAW,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER;

	FUNCTION check_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER;

	PROCEDURE enforce_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	);

END dbms_network_acl_admin;

CREATE OR REPLACE PACKAGE BODY dbms_network_acl_admin IS

	PROCEDURE create_acl(
		acl			IN VARCHAR2,
		description	IN VARCHAR2,
		principal	IN VARCHAR2,
		is_grant	IN BOOLEAN,
		privilege	IN VARCHAR2,
		start_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL,
		end_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_create_acl(
			acl, description, principal, is_grant, privilege, start_date, end_date
		);
	END;

	PROCEDURE drop_acl(
		acl			IN VARCHAR2
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_drop_acl(acl);
	END;

	PROCEDURE add_privilege(
		acl			IN VARCHAR2,
		principal	IN VARCHAR2,
		is_grant	IN BOOLEAN,
		privilege	IN VARCHAR2,
		position	IN INTEGER DEFAULT NULL,
		start_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL,
		end_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_add_privilege(
			acl, principal, is_grant, privilege, position, start_date, end_date
		);
	END;

	PROCEDURE delete_privilege(
		acl			IN VARCHAR2,
		principal	IN VARCHAR2,
		is_grant	IN BOOLEAN DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_delete_privilege(
			acl, principal, is_grant, privilege
		);
	END;

	PROCEDURE assign_acl(
		acl			IN VARCHAR2,
		host		IN VARCHAR2,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_assign_acl(
			acl, host, lower_port, upper_port
		);
	END;

	PROCEDURE unassign_acl(
		acl			IN VARCHAR2 DEFAULT NULL,
		host		IN VARCHAR2 DEFAULT NULL,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_unassign_acl(
			acl, host, lower_port, upper_port
		);
	END;

	PROCEDURE append_host_ace(
		host		IN VARCHAR2,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL,
		ace			IN sys.xs_ace_type DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		IF ace IS NULL THEN
			RAISE EXCEPTION 'ORA-24244: ace cannot be NULL'
				USING ERRCODE = '22023';
		END IF;
		PERFORM sys.ora_dbms_network_acl_append_host_ace_arr(
			host, lower_port, upper_port,
			ace.principal, ace.is_grant, ace.privileges,
			ace.start_date, ace.end_date, COALESCE(ace.invert, false)
		);
	END;

	PROCEDURE remove_host_ace(
		host				IN VARCHAR2,
		lower_port			IN INTEGER DEFAULT NULL,
		upper_port			IN INTEGER DEFAULT NULL,
		ace					IN sys.xs_ace_type DEFAULT NULL,
		remove_empty_acl	IN BOOLEAN DEFAULT FALSE
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		IF ace IS NULL THEN
			RAISE EXCEPTION 'ORA-24244: ace cannot be NULL'
				USING ERRCODE = '22023';
		END IF;
		IF ace.is_grant IS NULL THEN
			RAISE EXCEPTION 'ORA-24244: ace.is_grant cannot be NULL'
				USING ERRCODE = '22023';
		END IF;
		IF ace.privileges IS NULL OR COALESCE(array_length(ace.privileges, 1), 0) = 0 THEN
			RAISE EXCEPTION 'ORA-24244: ace.privileges cannot be NULL or empty'
				USING ERRCODE = '22023';
		END IF;
		PERFORM sys.ora_dbms_network_acl_remove_host_ace_arr(
			host, lower_port, upper_port,
			ace.principal, ace.is_grant, ace.privileges,
			remove_empty_acl, COALESCE(ace.invert, false)
		);
	END;

	PROCEDURE append_host_ace(
		host		IN VARCHAR2,
		lower_port	IN INTEGER DEFAULT NULL,
		upper_port	IN INTEGER DEFAULT NULL,
		principal	IN VARCHAR2 DEFAULT NULL,
		is_grant	IN BOOLEAN DEFAULT TRUE,
		privilege	IN VARCHAR2 DEFAULT NULL,
		start_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL,
		end_date	IN TIMESTAMP WITH TIME ZONE DEFAULT NULL
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_append_host_ace_arr(
			host, lower_port, upper_port,
			principal, is_grant, ARRAY[privilege],
			start_date, end_date, false
		);
	END;

	PROCEDURE remove_host_ace(
		host				IN VARCHAR2,
		lower_port			IN INTEGER DEFAULT NULL,
		upper_port			IN INTEGER DEFAULT NULL,
		principal			IN VARCHAR2 DEFAULT NULL,
		is_grant			IN BOOLEAN DEFAULT NULL,
		privilege			IN VARCHAR2 DEFAULT NULL,
		remove_empty_acl	IN BOOLEAN DEFAULT FALSE
	) IS
	BEGIN
		IF NOT sys.ora_net_acl_is_caller_superuser() THEN
			RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
				USING ERRCODE = '42501';
		END IF;
		PERFORM sys.ora_dbms_network_acl_remove_host_ace_arr(
			host, lower_port, upper_port,
			principal, is_grant,
			CASE WHEN privilege IS NULL THEN NULL ELSE ARRAY[privilege] END,
			remove_empty_acl, NULL
		);
	END;

	FUNCTION check_privilege(
		acl			IN VARCHAR2,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER IS
	BEGIN
		RETURN sys.ora_dbms_network_acl_check_privilege(acl, "user", privilege);
	END;

	FUNCTION check_privilege_aclid(
		aclid		IN RAW,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER IS
	BEGIN
		RETURN sys.ora_dbms_network_acl_check_privilege_aclid(aclid, "user", privilege);
	END;

	FUNCTION check_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER IS
	BEGIN
		RETURN sys.ora_dbms_network_acl_check_host(host, port, "user", privilege);
	END;

	PROCEDURE enforce_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		"user"		IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) IS
	BEGIN
		PERFORM sys.ora_dbms_network_acl_enforce_host(host, port, "user", privilege);
	END;

END dbms_network_acl_admin;

GRANT EXECUTE ON PACKAGE dbms_network_acl_admin TO PUBLIC;
