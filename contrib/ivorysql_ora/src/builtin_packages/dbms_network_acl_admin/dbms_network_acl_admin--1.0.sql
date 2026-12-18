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
 *   - Catalog tables: sys.network_acls, sys.network_acl_privileges,
 *     sys.network_acl_host_assignments
 *   - Data dictionary views: sys.dba_network_acls,
 *     sys.dba_network_acl_privileges, sys.user_network_acl_privileges
 *   - Classic 11g ACL API: CREATE_ACL, DROP_ACL, ADD_PRIVILEGE,
 *     DELETE_PRIVILEGE, ASSIGN_ACL, UNASSIGN_ACL, CHECK_PRIVILEGE,
 *     CHECK_PRIVILEGE_ACLID
 *   - Modern host ACE & enforcement helpers: APPEND_HOST_ACE,
 *     REMOVE_HOST_ACE, CHECK_HOST_PRIVILEGE, ENFORCE_HOST_PRIVILEGE
 *
 * Security model:
 *   - All mutating administration routines require superuser privileges
 *     checked against session_user (raising ORA-01031 otherwise).
 *   - Catalog tables are inaccessible to PUBLIC; ordinary users can inspect
 *     only their own privileges via sys.user_network_acl_privileges or
 *     evaluate their own access via CHECK_PRIVILEGE / CHECK_HOST_PRIVILEGE.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_network_acl_admin/dbms_network_acl_admin--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

-- -------------------------------------------------------------------------
-- 1. Catalog Tables
-- -------------------------------------------------------------------------

CREATE TABLE sys.network_acls (
	acl_id		bigserial PRIMARY KEY,
	acl_name	text NOT NULL UNIQUE,
	description	text,
	created_at	timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE sys.network_acl_privileges (
	priv_id		bigserial PRIMARY KEY,
	acl_id		bigint NOT NULL REFERENCES sys.network_acls(acl_id) ON DELETE CASCADE,
	principal	text NOT NULL,
	is_grant	boolean NOT NULL,
	privilege	text NOT NULL,
	start_date	timestamptz,
	end_date	timestamptz,
	position	integer NOT NULL,
	invert		boolean NOT NULL DEFAULT false,
	CONSTRAINT network_acl_priv_dates_chk
		CHECK (start_date IS NULL OR end_date IS NULL OR start_date <= end_date),
	CONSTRAINT network_acl_priv_unique
		UNIQUE (acl_id, principal, privilege, is_grant, invert)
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
	)
);

CREATE INDEX network_acl_host_assignments_host_idx
	ON sys.network_acl_host_assignments (host, lower_port, upper_port);

REVOKE ALL ON TABLE sys.network_acls FROM PUBLIC;
REVOKE ALL ON TABLE sys.network_acl_privileges FROM PUBLIC;
REVOKE ALL ON TABLE sys.network_acl_host_assignments FROM PUBLIC;
REVOKE ALL ON SEQUENCE sys.network_acls_acl_id_seq FROM PUBLIC;
REVOKE ALL ON SEQUENCE sys.network_acl_privileges_priv_id_seq FROM PUBLIC;
REVOKE ALL ON SEQUENCE sys.network_acl_host_assignments_assign_id_seq FROM PUBLIC;

-- -------------------------------------------------------------------------
-- 2. Internal Validation, Normalization, and Matching Helpers
-- -------------------------------------------------------------------------

CREATE FUNCTION sys.ora_net_acl_is_superuser()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
	SELECT COALESCE(
		(SELECT r.rolsuper FROM pg_catalog.pg_roles r WHERE r.rolname = session_user),
		false
	);
$func$;

CREATE FUNCTION sys.ora_net_acl_require_invoker_admin()
RETURNS void
LANGUAGE plpgsql
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_super boolean;
BEGIN
	SELECT COALESCE(
		(SELECT r.rolsuper FROM pg_catalog.pg_roles r WHERE r.rolname = current_user),
		false
	) INTO v_super;
	IF NOT v_super THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
			USING ERRCODE = '42501';
	END IF;
END;
$func$;

CREATE FUNCTION sys.ora_net_acl_require_admin()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	IF NOT sys.ora_net_acl_is_superuser() THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges for DBMS_NETWORK_ACL_ADMIN'
			USING ERRCODE = '42501';
	END IF;
END;
$func$;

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
	IF length(v_acl) > 4000 THEN
		RAISE EXCEPTION 'ORA-24244: ACL name exceeds maximum length'
			USING ERRCODE = '22023';
	END IF;
	RETURN v_acl;
END;
$func$;

CREATE FUNCTION sys.ora_net_acl_norm_principal(p_principal text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_p text;
BEGIN
	IF p_principal IS NULL OR length(btrim(p_principal)) = 0 THEN
		RAISE EXCEPTION 'ORA-24244: invalid principal: cannot be NULL or empty'
			USING ERRCODE = '22023';
	END IF;
	v_p := pg_catalog.lower(btrim(p_principal) COLLATE pg_catalog.U&"C");
	RETURN v_p;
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

CREATE FUNCTION sys.ora_net_acl_norm_host(p_host text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text;
	v_cidr cidr;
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
	-- Validate CIDR syntax eagerly if a slash is present
	IF position('/' IN v_host) > 0 THEN
		BEGIN
			v_cidr := v_host::cidr;
			v_host := text(v_cidr);
		EXCEPTION
			WHEN invalid_text_representation THEN
				RAISE EXCEPTION 'ORA-24244: invalid CIDR host specification "%"', p_host
					USING ERRCODE = '22023';
		END;
	END IF;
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

-- Returns a positive specificity score if p_pattern matches p_host, else 0.
-- Higher score = higher precedence (exact > CIDR/specific wildcard > '*').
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
BEGIN
	IF length(v_pat) = 0 OR length(v_host) = 0 THEN
		RETURN 0;
	END IF;

	-- 1. Global wildcard '*'
	IF v_pat = '*' THEN
		RETURN 1;
	END IF;

	-- 2. Exact hostname or IP address match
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

	-- 4. Domain wildcard (e.g., *.example.com matches a.example.com, not example.com)
	IF left(v_pat, 2) = '*.' THEN
		v_suffix := substr(v_pat, 2); -- '.example.com'
		IF length(v_host) > length(v_suffix) AND right(v_host, length(v_suffix)) = v_suffix THEN
			RETURN 200 + length(v_suffix);
		END IF;
		RETURN 0;
	END IF;

	-- 5. IPv4 trailing octet wildcard (e.g., 192.168.* or 192.168.1.*)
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
		v_prefix := substr(v_pat, 1, length(v_pat) - 1); -- '192.168.'
		IF left(host(v_inet), length(v_prefix)) = v_prefix THEN
			RETURN 300 + length(v_prefix);
		END IF;
		RETURN 0;
	END IF;

	RETURN 0;
END;
$func$;

-- Check whether an ACE principal applies to the target username (direct match,
-- PUBLIC, or role membership via pg_has_role).
CREATE FUNCTION sys.ora_net_acl_principal_matches(
	p_user text,
	p_principal text,
	p_invert boolean DEFAULT false
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_user text := pg_catalog.lower(btrim(COALESCE(p_user, '')) COLLATE pg_catalog.U&"C");
	v_prin text := pg_catalog.lower(btrim(COALESCE(p_principal, '')) COLLATE pg_catalog.U&"C");
	v_match boolean := false;
	v_user_exists boolean;
	v_prin_exists boolean;
BEGIN
	IF length(v_user) = 0 OR length(v_prin) = 0 THEN
		RETURN false;
	END IF;

	IF v_prin = 'public' OR v_user = v_prin THEN
		v_match := true;
	ELSE
		SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = v_user) INTO v_user_exists;
		SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = v_prin) INTO v_prin_exists;
		IF v_user_exists AND v_prin_exists THEN
			v_match := pg_catalog.pg_has_role(v_user, v_prin, 'MEMBER');
		END IF;
	END IF;

	IF COALESCE(p_invert, false) THEN
		RETURN NOT v_match;
	END IF;
	RETURN v_match;
END;
$func$;

-- Evaluate a single ACL by acl_id for (username, privilege).
-- Returns: 1 (granted), 0 (explicitly denied), NULL (no matching ACE).
-- Oracle semantics:
--   - Active time window: start_date <= now <= end_date (NULL = unbounded).
--   - Explicit DENY takes precedence over GRANT within an ACL.
--   - 'connect' implies 'resolve'; 'http' implies 'connect' and 'resolve'.
CREATE FUNCTION sys.ora_net_acl_eval_aclid(
	p_acl_id bigint,
	p_username text,
	p_privilege text
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_user text := sys.ora_net_acl_norm_principal(p_username);
	v_priv text := sys.ora_net_acl_norm_privilege(p_privilege);
	v_now timestamptz := clock_timestamp();
	v_has_grant boolean := false;
	v_rec record;
	v_priv_matches boolean;
BEGIN
	FOR v_rec IN
		SELECT principal, is_grant, privilege, invert
		FROM sys.network_acl_privileges
		WHERE acl_id = p_acl_id
			AND (start_date IS NULL OR start_date <= v_now)
			AND (end_date IS NULL OR end_date >= v_now)
		ORDER BY position ASC, priv_id ASC
	LOOP
		IF NOT sys.ora_net_acl_principal_matches(v_user, v_rec.principal, v_rec.invert) THEN
			CONTINUE;
		END IF;

		-- For DENY: match exact privilege (or denying 'connect' denies 'http'/'smtp' too?
		-- Match exact privilege directly; for GRANT allow Oracle implied privileges).
		IF NOT v_rec.is_grant THEN
			IF v_rec.privilege = v_priv THEN
				RETURN 0;
			END IF;
		ELSE
			v_priv_matches := (v_rec.privilege = v_priv)
				OR (v_priv = 'resolve' AND v_rec.privilege IN ('connect', 'http'))
				OR (v_priv = 'connect' AND v_rec.privilege = 'http');
			IF v_priv_matches THEN
				v_has_grant := true;
			END IF;
		END IF;
	END LOOP;

	IF v_has_grant THEN
		RETURN 1;
	END IF;
	RETURN NULL;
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
	v_prin text;
	v_priv text;
	v_acl_id bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	v_prin := sys.ora_net_acl_norm_principal(p_principal);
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

	INSERT INTO sys.network_acls (acl_name, description)
	VALUES (v_acl, p_description)
	RETURNING acl_id INTO v_acl_id;

	INSERT INTO sys.network_acl_privileges (
		acl_id, principal, is_grant, privilege, start_date, end_date, position
	)
	VALUES (
		v_acl_id, v_prin, p_is_grant, v_priv, p_start_date, p_end_date, 1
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
	v_prin text;
	v_priv text;
	v_acl_id bigint;
	v_pos integer;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	v_prin := sys.ora_net_acl_norm_principal(p_principal);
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

	SELECT acl_id INTO v_acl_id FROM sys.network_acls WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	IF p_position IS NULL THEN
		SELECT COALESCE(MAX(position), 0) + 1 INTO v_pos
		FROM sys.network_acl_privileges
		WHERE acl_id = v_acl_id;
	ELSE
		v_pos := p_position;
		UPDATE sys.network_acl_privileges
		SET position = position + 1
		WHERE acl_id = v_acl_id AND position >= v_pos;
	END IF;

	INSERT INTO sys.network_acl_privileges (
		acl_id, principal, is_grant, privilege, start_date, end_date, position
	)
	VALUES (
		v_acl_id, v_prin, p_is_grant, v_priv, p_start_date, p_end_date, v_pos
	)
	ON CONFLICT (acl_id, principal, privilege, is_grant, invert)
	DO UPDATE SET
		start_date = EXCLUDED.start_date,
		end_date = EXCLUDED.end_date,
		position = EXCLUDED.position;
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
	v_prin text;
	v_priv text := NULL;
	v_acl_id bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	v_prin := sys.ora_net_acl_norm_principal(p_principal);
	IF p_privilege IS NOT NULL AND length(btrim(p_privilege)) > 0 THEN
		v_priv := sys.ora_net_acl_norm_privilege(p_privilege);
	END IF;

	SELECT acl_id INTO v_acl_id FROM sys.network_acls WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	DELETE FROM sys.network_acl_privileges
	WHERE acl_id = v_acl_id
		AND principal = v_prin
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
	v_lower integer;
	v_upper integer;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_acl := sys.ora_net_acl_norm_acl(p_acl);
	v_host := sys.ora_net_acl_norm_host(p_host);
	SELECT o_lower, o_upper INTO v_lower, v_upper
	FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);

	SELECT acl_id INTO v_acl_id FROM sys.network_acls WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	-- Oracle semantics: assigning an ACL to the exact same (host, lower_port, upper_port)
	-- replaces any previous assignment for that exact host/port tuple.
	DELETE FROM sys.network_acl_host_assignments
	WHERE host = v_host
		AND lower_port IS NOT DISTINCT FROM v_lower
		AND upper_port IS NOT DISTINCT FROM v_upper;

	INSERT INTO sys.network_acl_host_assignments (acl_id, host, lower_port, upper_port)
	VALUES (v_acl_id, v_host, v_lower, v_upper);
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
	v_acl_id bigint := NULL;
	v_host text := NULL;
	v_lower integer := NULL;
	v_upper integer := NULL;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	IF p_acl IS NOT NULL AND length(btrim(p_acl)) > 0 THEN
		SELECT acl_id INTO v_acl_id
		FROM sys.network_acls
		WHERE acl_name = sys.ora_net_acl_norm_acl(p_acl);
		IF NOT FOUND THEN
			RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', p_acl
				USING ERRCODE = '02000';
		END IF;
	END IF;

	IF p_host IS NOT NULL AND length(btrim(p_host)) > 0 THEN
		v_host := sys.ora_net_acl_norm_host(p_host);
	END IF;

	IF p_lower_port IS NOT NULL OR p_upper_port IS NOT NULL THEN
		SELECT o_lower, o_upper INTO v_lower, v_upper
		FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);
	END IF;

	DELETE FROM sys.network_acl_host_assignments
	WHERE (v_acl_id IS NULL OR acl_id = v_acl_id)
		AND (v_host IS NULL OR host = v_host)
		AND (v_lower IS NULL OR lower_port = v_lower)
		AND (v_upper IS NULL OR upper_port = v_upper);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_append_host_ace(
	p_host text,
	p_lower_port integer DEFAULT NULL,
	p_upper_port integer DEFAULT NULL,
	p_principal text DEFAULT NULL,
	p_is_grant boolean DEFAULT true,
	p_privilege text DEFAULT NULL,
	p_start_date timestamptz DEFAULT NULL,
	p_end_date timestamptz DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text;
	v_prin text;
	v_priv text;
	v_lower integer;
	v_upper integer;
	v_acl_id bigint;
	v_acl_name text;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_host := sys.ora_net_acl_norm_host(p_host);
	v_prin := sys.ora_net_acl_norm_principal(p_principal);
	v_priv := sys.ora_net_acl_norm_privilege(p_privilege);
	IF p_is_grant IS NULL THEN
		RAISE EXCEPTION 'ORA-24244: is_grant cannot be NULL'
			USING ERRCODE = '22023';
	END IF;
	IF p_start_date IS NOT NULL AND p_end_date IS NOT NULL AND p_start_date > p_end_date THEN
		RAISE EXCEPTION 'ORA-24244: start_date cannot be later than end_date'
			USING ERRCODE = '22023';
	END IF;

	SELECT o_lower, o_upper INTO v_lower, v_upper
	FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);

	SELECT a.acl_id, a.acl_name
	INTO v_acl_id, v_acl_name
	FROM sys.network_acl_host_assignments ha
	JOIN sys.network_acls a ON a.acl_id = ha.acl_id
	WHERE ha.host = v_host
		AND ha.lower_port IS NOT DISTINCT FROM v_lower
		AND ha.upper_port IS NOT DISTINCT FROM v_upper
	LIMIT 1;

	IF NOT FOUND THEN
		v_acl_name := 'NETWORK_ACL_' || md5(v_host || ':' || COALESCE(v_lower::text, '*') || ':' || COALESCE(v_upper::text, '*'));
		INSERT INTO sys.network_acls (acl_name, description)
		VALUES (v_acl_name, 'Auto-created host ACL for ' || v_host)
		ON CONFLICT (acl_name) DO UPDATE SET description = sys.network_acls.description
		RETURNING acl_id INTO v_acl_id;

		INSERT INTO sys.network_acl_host_assignments (acl_id, host, lower_port, upper_port)
		VALUES (v_acl_id, v_host, v_lower, v_upper);
	END IF;

	PERFORM sys.ora_dbms_network_acl_add_privilege(
		v_acl_name, v_prin, p_is_grant, v_priv, NULL, p_start_date, p_end_date
	);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_remove_host_ace(
	p_host text,
	p_lower_port integer DEFAULT NULL,
	p_upper_port integer DEFAULT NULL,
	p_principal text DEFAULT NULL,
	p_is_grant boolean DEFAULT NULL,
	p_privilege text DEFAULT NULL,
	p_remove_empty_acl boolean DEFAULT false
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_host text;
	v_prin text;
	v_priv text := NULL;
	v_lower integer;
	v_upper integer;
	v_acl_id bigint;
	v_acl_name text;
	v_cnt bigint;
BEGIN
	PERFORM sys.ora_net_acl_require_admin();

	v_host := sys.ora_net_acl_norm_host(p_host);
	v_prin := sys.ora_net_acl_norm_principal(p_principal);
	IF p_privilege IS NOT NULL AND length(btrim(p_privilege)) > 0 THEN
		v_priv := sys.ora_net_acl_norm_privilege(p_privilege);
	END IF;

	SELECT o_lower, o_upper INTO v_lower, v_upper
	FROM sys.ora_net_acl_validate_ports(p_lower_port, p_upper_port);

	SELECT a.acl_id, a.acl_name
	INTO v_acl_id, v_acl_name
	FROM sys.network_acl_host_assignments ha
	JOIN sys.network_acls a ON a.acl_id = ha.acl_id
	WHERE ha.host = v_host
		AND ha.lower_port IS NOT DISTINCT FROM v_lower
		AND ha.upper_port IS NOT DISTINCT FROM v_upper
	LIMIT 1;

	IF NOT FOUND THEN
		RETURN;
	END IF;

	DELETE FROM sys.network_acl_privileges
	WHERE acl_id = v_acl_id
		AND principal = v_prin
		AND (p_is_grant IS NULL OR is_grant = p_is_grant)
		AND (v_priv IS NULL OR privilege = v_priv);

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

CREATE FUNCTION sys.ora_dbms_network_acl_check_privilege(
	p_acl text,
	p_username text,
	p_privilege text
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_acl text := sys.ora_net_acl_norm_acl(p_acl);
	v_user text := sys.ora_net_acl_norm_principal(COALESCE(p_username, session_user::text));
	v_acl_id bigint;
BEGIN
	IF v_user <> pg_catalog.lower(session_user::text COLLATE pg_catalog.U&"C")
		AND NOT sys.ora_net_acl_is_superuser() THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges to check ACL for another user'
			USING ERRCODE = '42501';
	END IF;

	SELECT acl_id INTO v_acl_id FROM sys.network_acls WHERE acl_name = v_acl;
	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-31001: resource handle or path name "%" not found', v_acl
			USING ERRCODE = '02000';
	END IF;

	RETURN sys.ora_net_acl_eval_aclid(v_acl_id, v_user, p_privilege);
END;
$func$;

CREATE FUNCTION sys.ora_dbms_network_acl_check_privilege_aclid(
	p_aclid bigint,
	p_username text,
	p_privilege text
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_user text := sys.ora_net_acl_norm_principal(COALESCE(p_username, session_user::text));
BEGIN
	IF v_user <> pg_catalog.lower(session_user::text COLLATE pg_catalog.U&"C")
		AND NOT sys.ora_net_acl_is_superuser() THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges to check ACL for another user'
			USING ERRCODE = '42501';
	END IF;

	IF p_aclid IS NULL OR NOT EXISTS (SELECT 1 FROM sys.network_acls WHERE acl_id = p_aclid) THEN
		RAISE EXCEPTION 'ORA-31001: ACL ID "%" not found', p_aclid
			USING ERRCODE = '02000';
	END IF;

	RETURN sys.ora_net_acl_eval_aclid(p_aclid, v_user, p_privilege);
END;
$func$;

-- Evaluate host-level network ACL privilege for a user (and optional port).
-- Returns: 1 (granted), 0 (denied), NULL (no matching ACL/ACE).
CREATE FUNCTION sys.ora_dbms_network_acl_check_host(
	p_host text,
	p_port integer DEFAULT NULL,
	p_username text DEFAULT NULL,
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
	v_user text := sys.ora_net_acl_norm_principal(COALESCE(p_username, session_user::text));
	v_priv text := sys.ora_net_acl_norm_privilege(p_privilege);
	v_rec record;
	v_res integer;
BEGIN
	IF v_user <> pg_catalog.lower(session_user::text COLLATE pg_catalog.U&"C")
		AND NOT sys.ora_net_acl_is_superuser() THEN
		RAISE EXCEPTION 'ORA-01031: insufficient privileges to check ACL for another user'
			USING ERRCODE = '42501';
	END IF;

	IF p_port IS NOT NULL AND (p_port < 1 OR p_port > 65535) THEN
		RAISE EXCEPTION 'ORA-24244: invalid port %', p_port
			USING ERRCODE = '22023';
	END IF;

	-- Select matching host assignments in strict Oracle precedence order:
	--   1. Most specific host match score DESC
	--   2. When a port is supplied, bounded port ranges before unbounded (NULL)
	--      with narrower ranges preferred; when port is NULL (e.g., UTL_INADDR),
	--      only host-wide (lower_port IS NULL) ACLs apply.
	FOR v_rec IN
		SELECT
			ha.acl_id,
			sys.ora_net_acl_host_match_score(ha.host, v_host) AS score,
			CASE WHEN ha.lower_port IS NOT NULL THEN 1 ELSE 0 END AS has_port,
			COALESCE(ha.upper_port - ha.lower_port, 65536) AS port_span
		FROM sys.network_acl_host_assignments ha
		WHERE sys.ora_net_acl_host_match_score(ha.host, v_host) > 0
			AND (
				(p_port IS NULL AND ha.lower_port IS NULL)
				OR (p_port IS NOT NULL AND (
					ha.lower_port IS NULL
					OR (p_port BETWEEN ha.lower_port AND ha.upper_port)
				))
			)
		ORDER BY score DESC, has_port DESC, port_span ASC, ha.assign_id ASC
	LOOP
		v_res := sys.ora_net_acl_eval_aclid(v_rec.acl_id, v_user, v_priv);
		-- Oracle host ACL evaluation stops at the highest-precedence assigned ACL
		-- for the host (returning 1, 0, or NULL if the user has no ACE there).
		RETURN v_res;
	END LOOP;

	RETURN NULL;
END;
$func$;

-- Enforce host ACL access: raises ORA-24247 unless explicitly granted (result = 1).
CREATE FUNCTION sys.ora_dbms_network_acl_enforce_host(
	p_host text,
	p_port integer DEFAULT NULL,
	p_username text DEFAULT NULL,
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
	v_allowed := sys.ora_dbms_network_acl_check_host(p_host, p_port, p_username, p_privilege);
	IF v_allowed IS DISTINCT FROM 1 THEN
		RAISE EXCEPTION 'ORA-24247: network access denied by access control list (ACL)'
			USING ERRCODE = '42501';
	END IF;
END;
$func$;

-- Lock down internal helper privileges: mutators are superuser-guarded inside,
-- and we also revoke PUBLIC execute on internal helper routines.
REVOKE ALL ON FUNCTION sys.ora_net_acl_is_superuser() FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_require_admin() FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_net_acl_eval_aclid(bigint, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_create_acl(text, text, text, boolean, text, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_drop_acl(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_add_privilege(text, text, boolean, text, integer, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_delete_privilege(text, text, boolean, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_assign_acl(text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_unassign_acl(text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_append_host_ace(text, integer, integer, text, boolean, text, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_dbms_network_acl_remove_host_ace(text, integer, integer, text, boolean, text, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION sys.ora_dbms_network_acl_check_privilege(text, text, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION sys.ora_dbms_network_acl_check_privilege_aclid(bigint, text, text) TO PUBLIC;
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
	a.acl_id AS aclid
FROM sys.network_acl_host_assignments ha
JOIN sys.network_acls a ON a.acl_id = ha.acl_id;

CREATE VIEW sys.dba_network_acl_privileges AS
SELECT
	a.acl_name AS acl,
	a.acl_id AS aclid,
	p.principal,
	p.privilege,
	CASE WHEN p.is_grant THEN 'true' ELSE 'false' END AS is_grant,
	CASE WHEN p.invert THEN 'true' ELSE 'false' END AS invert,
	p.start_date,
	p.end_date
FROM sys.network_acl_privileges p
JOIN sys.network_acls a ON a.acl_id = p.acl_id;

CREATE VIEW sys.user_network_acl_privileges AS
SELECT
	ha.host,
	ha.lower_port,
	ha.upper_port,
	p.privilege,
	CASE WHEN p.is_grant THEN 'granted' ELSE 'denied' END AS status
FROM sys.network_acl_privileges p
JOIN sys.network_acl_host_assignments ha ON ha.acl_id = p.acl_id
WHERE sys.ora_net_acl_principal_matches(current_user::text, p.principal, p.invert)
	AND (p.start_date IS NULL OR p.start_date <= clock_timestamp())
	AND (p.end_date IS NULL OR p.end_date >= clock_timestamp());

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

	-- Modern host ACE convenience API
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

	-- Privilege evaluation API
	FUNCTION check_privilege(
		acl			IN VARCHAR2,
		username	IN VARCHAR2,
		privilege	IN VARCHAR2
	) RETURN INTEGER;

	FUNCTION check_privilege_aclid(
		aclid		IN BIGINT,
		username	IN VARCHAR2,
		privilege	IN VARCHAR2
	) RETURN INTEGER;

	FUNCTION check_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		username	IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER;

	PROCEDURE enforce_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		username	IN VARCHAR2 DEFAULT NULL,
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
		PERFORM sys.ora_dbms_network_acl_create_acl(
			acl, description, principal, is_grant, privilege, start_date, end_date
		);
	END;

	PROCEDURE drop_acl(
		acl			IN VARCHAR2
	) IS
	BEGIN
		PERFORM sys.ora_net_acl_require_invoker_admin();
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
		PERFORM sys.ora_dbms_network_acl_unassign_acl(
			acl, host, lower_port, upper_port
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
		PERFORM sys.ora_dbms_network_acl_append_host_ace(
			host, lower_port, upper_port, principal, is_grant, privilege, start_date, end_date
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
		PERFORM sys.ora_net_acl_require_invoker_admin();
		PERFORM sys.ora_dbms_network_acl_remove_host_ace(
			host, lower_port, upper_port, principal, is_grant, privilege, remove_empty_acl
		);
	END;

	FUNCTION check_privilege(
		acl			IN VARCHAR2,
		username	IN VARCHAR2,
		privilege	IN VARCHAR2
	) RETURN INTEGER IS
	BEGIN
		RETURN sys.ora_dbms_network_acl_check_privilege(
			acl, COALESCE(username, current_user::text), privilege
		);
	END;

	FUNCTION check_privilege_aclid(
		aclid		IN BIGINT,
		username	IN VARCHAR2,
		privilege	IN VARCHAR2
	) RETURN INTEGER IS
	BEGIN
		RETURN sys.ora_dbms_network_acl_check_privilege_aclid(
			aclid, COALESCE(username, current_user::text), privilege
		);
	END;

	FUNCTION check_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		username	IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) RETURN INTEGER IS
	BEGIN
		RETURN sys.ora_dbms_network_acl_check_host(
			host, port, COALESCE(username, current_user::text), privilege
		);
	END;

	PROCEDURE enforce_host_privilege(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT NULL,
		username	IN VARCHAR2 DEFAULT NULL,
		privilege	IN VARCHAR2 DEFAULT 'connect'
	) IS
	BEGIN
		PERFORM sys.ora_dbms_network_acl_enforce_host(
			host, port, COALESCE(username, current_user::text), privilege
		);
	END;

END dbms_network_acl_admin;

GRANT EXECUTE ON PACKAGE dbms_network_acl_admin TO PUBLIC;
