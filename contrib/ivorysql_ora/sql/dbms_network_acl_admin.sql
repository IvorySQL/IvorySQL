-- Test Oracle-compatible DBMS_NETWORK_ACL_ADMIN package (#2053)
\pset format unaligned

CREATE ROLE regress_acl_role;
CREATE USER regress_acl_alice;
CREATE USER regress_acl_bob;
GRANT regress_acl_role TO regress_acl_alice;

-- 1. Classic 11g ACL lifecycle: CREATE_ACL, ADD_PRIVILEGE, CHECK_PRIVILEGE, CHECK_PRIVILEGE_ACLID, DELETE_PRIVILEGE
BEGIN
	dbms_network_acl_admin.create_acl(
		acl         => '/sys/acls/regress_basic.xml',
		description => 'Basic regression ACL',
		principal   => 'regress_acl_role',
		is_grant    => TRUE,
		privilege   => 'connect'
	);
END;
/

-- Role inheritance: alice inherits connect (and implied resolve) from regress_acl_role; bob has NULL
SELECT dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'connect') AS alice_conn,
       dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'resolve') AS alice_res,
       dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_bob', 'connect') AS bob_conn;

-- CHECK_PRIVILEGE_ACLID matches CHECK_PRIVILEGE
SELECT dbms_network_acl_admin.check_privilege_aclid(aclid, 'regress_acl_alice', 'connect') AS alice_by_id
FROM sys.dba_network_acl_privileges
WHERE acl = '/sys/acls/regress_basic.xml' AND principal = 'regress_acl_role' AND privilege = 'connect';

-- Explicit DENY overrides GRANT within the same ACL
BEGIN
	dbms_network_acl_admin.add_privilege(
		acl       => '/sys/acls/regress_basic.xml',
		principal => 'regress_acl_alice',
		is_grant  => FALSE,
		privilege => 'connect'
	);
END;
/
SELECT dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'connect') AS alice_denied;

-- DELETE_PRIVILEGE removes the DENY and restores role-inherited GRANT
BEGIN
	dbms_network_acl_admin.delete_privilege(
		acl       => '/sys/acls/regress_basic.xml',
		principal => 'regress_acl_alice',
		is_grant  => FALSE,
		privilege => 'connect'
	);
END;
/
SELECT dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'connect') AS alice_restored;

-- 2. Host matching & precedence: exact > CIDR > IPv4 wildcard > domain wildcard > '*'
BEGIN
	dbms_network_acl_admin.create_acl('/sys/acls/regress_wild.xml', 'Wildcard', 'regress_acl_alice', FALSE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_dom.xml', 'Domain', 'regress_acl_alice', TRUE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_exact.xml', 'Exact', 'regress_acl_alice', FALSE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_cidr8.xml', 'CIDR8', 'regress_acl_alice', FALSE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_cidr16.xml', 'CIDR16', 'regress_acl_alice', TRUE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_ipwild.xml', 'IPv4Wild', 'regress_acl_alice', TRUE, 'connect');

	dbms_network_acl_admin.assign_acl('/sys/acls/regress_wild.xml', '*');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_dom.xml', '*.example.com');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_exact.xml', 'blocked.example.com');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_cidr8.xml', '10.0.0.0/8');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_cidr16.xml', '10.1.0.0/16');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_ipwild.xml', '192.168.1.*');
END;
/

-- Precedence checks:
--   api.example.com -> *.example.com (1)
--   example.com -> does NOT match *.example.com, falls through to * (0)
--   blocked.example.com -> exact match overrides *.example.com (0)
--   10.1.2.3 -> /16 overrides /8 (1); 10.2.2.3 -> /8 (0)
--   192.168.1.50 -> matches 192.168.1.* (1); 192.168.10.50 -> does NOT match 192.168.1.*, falls through to * (0)
SELECT dbms_network_acl_admin.check_host_privilege('api.example.com', NULL, 'regress_acl_alice', 'connect') AS sub_dom,
       dbms_network_acl_admin.check_host_privilege('example.com', NULL, 'regress_acl_alice', 'connect') AS bare_dom,
       dbms_network_acl_admin.check_host_privilege('blocked.example.com', NULL, 'regress_acl_alice', 'connect') AS exact_deny,
       dbms_network_acl_admin.check_host_privilege('10.1.2.3', NULL, 'regress_acl_alice', 'connect') AS cidr16_allow,
       dbms_network_acl_admin.check_host_privilege('10.2.2.3', NULL, 'regress_acl_alice', 'connect') AS cidr8_deny,
       dbms_network_acl_admin.check_host_privilege('192.168.1.50', NULL, 'regress_acl_alice', 'connect') AS ipwild_hit,
       dbms_network_acl_admin.check_host_privilege('192.168.10.50', NULL, 'regress_acl_alice', 'connect') AS ipwild_miss;

-- 3. Port range precedence & modern APPEND_HOST_ACE / REMOVE_HOST_ACE
BEGIN
	dbms_network_acl_admin.append_host_ace(
		host       => 'smtp.internal.test',
		lower_port => 25,
		upper_port => 25,
		principal  => 'regress_acl_bob',
		is_grant   => TRUE,
		privilege  => 'connect'
	);
	dbms_network_acl_admin.append_host_ace(
		host       => 'smtp.internal.test',
		lower_port => 1,
		upper_port => 1024,
		principal  => 'regress_acl_bob',
		is_grant   => FALSE,
		privilege  => 'connect'
	);
END;
/

-- Port 25 hits narrower range (25..25 -> 1); port 80 hits wider range (1..1024 -> 0);
-- port NULL does NOT match port-scoped ACLs (falls back to * -> NULL for bob)
SELECT dbms_network_acl_admin.check_host_privilege('smtp.internal.test', 25, 'regress_acl_bob', 'connect') AS port25,
       dbms_network_acl_admin.check_host_privilege('smtp.internal.test', 80, 'regress_acl_bob', 'connect') AS port80,
       dbms_network_acl_admin.check_host_privilege('smtp.internal.test', NULL, 'regress_acl_bob', 'connect') AS no_port;

-- Time window expiration: expired ACE is ignored
BEGIN
	dbms_network_acl_admin.append_host_ace(
		host       => 'expired.internal.test',
		principal  => 'regress_acl_bob',
		is_grant   => TRUE,
		privilege  => 'connect',
		start_date => '2000-01-01 00:00:00+00'::timestamptz,
		end_date   => '2000-01-02 00:00:00+00'::timestamptz
	);
END;
/
SELECT dbms_network_acl_admin.check_host_privilege('expired.internal.test', NULL, 'regress_acl_bob', 'connect') AS expired_priv;

-- 4. Ordinary user enforcement & security isolation
SET SESSION AUTHORIZATION regress_acl_alice;

-- Alice can query her own privileges via user_network_acl_privileges
SELECT host, privilege, status
FROM sys.user_network_acl_privileges
WHERE host IN ('*.example.com', 'blocked.example.com')
ORDER BY host;

-- Alice is permitted on api.example.com
BEGIN
	dbms_network_acl_admin.enforce_host_privilege('api.example.com', NULL, NULL, 'connect');
	RAISE NOTICE 'alice_enforce_ok';
END;
/

\set VERBOSITY terse

-- Alice is denied on blocked.example.com (ORA-24247)
BEGIN
	dbms_network_acl_admin.enforce_host_privilege('blocked.example.com', NULL, NULL, 'connect');
END;
/

-- Ordinary user cannot mutate ACLs (ORA-01031)
BEGIN
	dbms_network_acl_admin.create_acl('/sys/acls/unauth.xml', 'x', 'regress_acl_alice', TRUE, 'connect');
END;
/

-- Ordinary user cannot probe another user's ACL privileges (ORA-01031)
SELECT dbms_network_acl_admin.check_host_privilege('api.example.com', NULL, 'regress_acl_bob', 'connect');

-- Ordinary user cannot read DBA views
SELECT count(*) FROM sys.dba_network_acls;

RESET SESSION AUTHORIZATION;

-- 5. Validation errors
BEGIN
	dbms_network_acl_admin.create_acl('/sys/acls/regress_basic.xml', 'dup', 'regress_acl_bob', TRUE, 'connect');
END;
/
BEGIN
	dbms_network_acl_admin.create_acl('/sys/acls/bad_priv.xml', 'bad', 'regress_acl_bob', TRUE, 'drop_database');
END;
/
BEGIN
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_basic.xml', 'bad/cidr/host');
END;
/
BEGIN
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_basic.xml', 'port.test', 8080, 80);
END;
/
BEGIN
	dbms_network_acl_admin.drop_acl('/sys/acls/does_not_exist.xml');
END;
/

\set VERBOSITY default

-- 6. Cleanup all test ACLs and roles
BEGIN
	dbms_network_acl_admin.remove_host_ace('smtp.internal.test', 25, 25, 'regress_acl_bob', TRUE, 'connect', TRUE);
	dbms_network_acl_admin.remove_host_ace('smtp.internal.test', 1, 1024, 'regress_acl_bob', FALSE, 'connect', TRUE);
	dbms_network_acl_admin.remove_host_ace('expired.internal.test', NULL, NULL, 'regress_acl_bob', TRUE, 'connect', TRUE);
	dbms_network_acl_admin.unassign_acl(host => '192.168.1.*');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_basic.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_wild.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_dom.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_exact.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_cidr8.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_cidr16.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_ipwild.xml');
END;
/

SELECT count(*) AS remaining_acls FROM sys.dba_network_acls;
SELECT count(*) AS remaining_privs FROM sys.dba_network_acl_privileges;

DROP USER regress_acl_alice;
DROP USER regress_acl_bob;
DROP ROLE regress_acl_role;
