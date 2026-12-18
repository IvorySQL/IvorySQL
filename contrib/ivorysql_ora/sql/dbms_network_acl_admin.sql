-- Test Oracle-compatible DBMS_NETWORK_ACL_ADMIN package (#2053)
\pset format unaligned

CREATE ROLE regress_acl_role;
CREATE USER regress_acl_alice;
CREATE USER "Regress_Acl_Alice";
CREATE USER regress_acl_bob;
GRANT regress_acl_role TO regress_acl_alice;

-- 1. Classic 11g ACL lifecycle, relative path normalization, role inheritance, RAW aclid, and position precedence
BEGIN
	dbms_network_acl_admin.create_acl(
		acl         => 'regress_basic.xml',
		description => 'Basic regression ACL',
		principal   => 'regress_acl_role',
		is_grant    => TRUE,
		privilege   => 'connect'
	);
END;
/

-- Relative name resolves to /sys/acls/regress_basic.xml; alice inherits connect + implied resolve;
-- quoted case-distinct "Regress_Acl_Alice" and bob get NULL (no case-folding bypass).
SELECT dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'connect') AS alice_conn,
       dbms_network_acl_admin.check_privilege('regress_basic.xml', 'regress_acl_alice', 'resolve') AS alice_res,
       dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'Regress_Acl_Alice', 'connect') AS quoted_alice,
       dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_bob', 'connect') AS bob_conn;

-- CHECK_PRIVILEGE_ACLID accepts RAW aclid from dba_network_acl_privileges
SELECT dbms_network_acl_admin.check_privilege_aclid(aclid, 'regress_acl_alice', 'connect') AS alice_by_id
FROM sys.dba_network_acl_privileges
WHERE acl = '/sys/acls/regress_basic.xml' AND principal = 'regress_acl_role' AND privilege = 'connect';

-- Position 1 DENY takes precedence over later GRANT; DELETE_PRIVILEGE restores GRANT
BEGIN
	dbms_network_acl_admin.add_privilege(
		acl       => 'regress_basic.xml',
		principal => 'regress_acl_alice',
		is_grant  => FALSE,
		privilege => 'connect',
		position  => 1
	);
END;
/
SELECT dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'connect') AS alice_denied;

BEGIN
	dbms_network_acl_admin.delete_privilege(
		acl       => 'regress_basic.xml',
		principal => 'regress_acl_alice',
		is_grant  => FALSE,
		privilege => 'connect'
	);
END;
/
SELECT dbms_network_acl_admin.check_privilege('/sys/acls/regress_basic.xml', 'regress_acl_alice', 'connect') AS alice_restored;

-- 2. Host matching & unified specificity: exact > CIDR & IPv4 wildcard (by prefix len) > domain wildcard > '*'
BEGIN
	dbms_network_acl_admin.create_acl('/sys/acls/regress_wild.xml', 'Wildcard', 'regress_acl_alice', FALSE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_dom.xml', 'Domain', 'regress_acl_alice', TRUE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_exact.xml', 'Exact', 'regress_acl_alice', FALSE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_cidr8.xml', 'CIDR8', 'regress_acl_alice', FALSE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_cidr16.xml', 'CIDR16', 'regress_acl_alice', TRUE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_ipwild.xml', 'IPv4Wild', 'regress_acl_alice', TRUE, 'connect');
	dbms_network_acl_admin.create_acl('/sys/acls/regress_ipv6.xml', 'IPv6', 'regress_acl_alice', TRUE, 'connect');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_wild.xml', '*');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_dom.xml', '*.example.com');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_exact.xml', 'blocked.example.com');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_cidr8.xml', '192.0.0.0/8');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_cidr16.xml', '192.168.0.0/16');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_ipwild.xml', '192.0.2.*');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_ipv6.xml', '2001:db8:0:0:0:0:0:1');
END;
/

-- Precedence & canonicalization checks:
--   192.168.5.5 -> 192.168.0.0/16 beats nested 192.0.0.0/8 => 1
--   192.0.2.50 -> 192.0.2.* (/24) beats 192.0.0.0/8 (/8) => 1
--   192.0.20.50 -> falls back to 192.0.0.0/8 => 0
--   2001:db8::1 -> matches canonicalized 2001:db8:0:0:0:0:0:1 => 1
SELECT dbms_network_acl_admin.check_host_privilege('api.example.com', NULL, 'regress_acl_alice', 'connect') AS sub_dom,
       dbms_network_acl_admin.check_host_privilege('example.com', NULL, 'regress_acl_alice', 'connect') AS bare_dom,
       dbms_network_acl_admin.check_host_privilege('blocked.example.com', NULL, 'regress_acl_alice', 'connect') AS exact_deny,
       dbms_network_acl_admin.check_host_privilege('192.168.5.5', NULL, 'regress_acl_alice', 'connect') AS cidr16_beats_cidr8,
       dbms_network_acl_admin.check_host_privilege('192.0.2.50', NULL, 'regress_acl_alice', 'connect') AS ipwild24_beats_cidr8,
       dbms_network_acl_admin.check_host_privilege('192.0.20.50', NULL, 'regress_acl_alice', 'connect') AS cidr8_deny,
       dbms_network_acl_admin.check_host_privilege('2001:db8::1', NULL, 'regress_acl_alice', 'connect') AS ipv6_norm;

-- 3. Port-scoped ACLs, resolve exclusion, modern sys.xs_ace_type overload, and shared-ACL copy-on-write
BEGIN
	dbms_network_acl_admin.append_host_ace(
		host       => 'smtp.internal.test',
		lower_port => 25,
		upper_port => 25,
		ace        => ROW('regress_acl_bob', TRUE, ARRAY['connect'], NULL, NULL, FALSE)::sys.xs_ace_type
	);
	dbms_network_acl_admin.append_host_ace(
		host       => 'smtp.internal.test',
		lower_port => 80,
		upper_port => 90,
		principal  => 'regress_acl_bob',
		is_grant   => FALSE,
		privilege  => 'connect'
	);
END;
/

-- Port 25 granted (1); port 80 denied (0); resolve ignores port-scoped ACLs (NULL for bob)
SELECT dbms_network_acl_admin.check_host_privilege('smtp.internal.test', 25, 'regress_acl_bob', 'connect') AS port25,
       dbms_network_acl_admin.check_host_privilege('smtp.internal.test', 80, 'regress_acl_bob', 'connect') AS port80,
       dbms_network_acl_admin.check_host_privilege('smtp.internal.test', 25, 'regress_acl_bob', 'resolve') AS res_ignores_port;

-- Structured REMOVE_HOST_ACE treats NULL invert as false and preserves invert=true ACE
BEGIN
	dbms_network_acl_admin.append_host_ace(
		host => 'inv.internal.test',
		ace  => ROW('regress_acl_bob', TRUE, ARRAY['connect'], NULL, NULL, FALSE)::sys.xs_ace_type
	);
	dbms_network_acl_admin.append_host_ace(
		host => 'inv.internal.test',
		ace  => ROW('regress_acl_bob', TRUE, ARRAY['connect'], NULL, NULL, TRUE)::sys.xs_ace_type
	);
	dbms_network_acl_admin.remove_host_ace(
		host             => 'inv.internal.test',
		ace              => ROW('regress_acl_bob', TRUE, ARRAY['connect'], NULL, NULL, NULL)::sys.xs_ace_type,
		remove_empty_acl => FALSE
	);
END;
/
SELECT count(*) AS inv_ace_kept
FROM sys.dba_network_acl_privileges p
JOIN sys.dba_network_acls a ON a.aclid = p.aclid
WHERE a.host = 'inv.internal.test' AND p.invert = 'true';

-- Copy-on-write: shared ACL assigned to two hosts; removing ACE on host A keeps host B intact
BEGIN
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_basic.xml', 'shared-a.test');
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_basic.xml', 'shared-b.test');
	dbms_network_acl_admin.remove_host_ace('shared-a.test', NULL, NULL, 'regress_acl_role', TRUE, 'connect', FALSE);
END;
/
SELECT dbms_network_acl_admin.check_host_privilege('shared-a.test', NULL, 'regress_acl_alice', 'connect') AS shared_a_removed,
       dbms_network_acl_admin.check_host_privilege('shared-b.test', NULL, 'regress_acl_alice', 'connect') AS shared_b_intact;

-- Time window coverage: expired (NULL), future (NULL), and active bounded window (1)
BEGIN
	dbms_network_acl_admin.append_host_ace(
		host       => 'expired.internal.test',
		principal  => 'regress_acl_bob',
		is_grant   => TRUE,
		privilege  => 'connect',
		start_date => '2000-01-01 00:00:00+00'::timestamptz,
		end_date   => '2000-01-02 00:00:00+00'::timestamptz
	);
	dbms_network_acl_admin.append_host_ace(
		host       => 'future.internal.test',
		principal  => 'regress_acl_bob',
		is_grant   => TRUE,
		privilege  => 'connect',
		start_date => '2999-01-01 00:00:00+00'::timestamptz,
		end_date   => '2999-12-31 00:00:00+00'::timestamptz
	);
	dbms_network_acl_admin.append_host_ace(
		host       => 'active.internal.test',
		principal  => 'regress_acl_bob',
		is_grant   => TRUE,
		privilege  => 'connect',
		start_date => '2000-01-01 00:00:00+00'::timestamptz,
		end_date   => '2999-12-31 00:00:00+00'::timestamptz
	);
END;
/
SELECT dbms_network_acl_admin.check_host_privilege('expired.internal.test', NULL, 'regress_acl_bob', 'connect') AS expired_priv,
       dbms_network_acl_admin.check_host_privilege('future.internal.test', NULL, 'regress_acl_bob', 'connect') AS future_priv,
       dbms_network_acl_admin.check_host_privilege('active.internal.test', NULL, 'regress_acl_bob', 'connect') AS active_priv;

-- 4. Ordinary user & SET ROLE consistency + effective USER_NETWORK_ACL_PRIVILEGES view
SET ROLE regress_acl_alice;

-- Default check with omitted user works under SET ROLE and matches view
SELECT dbms_network_acl_admin.check_host_privilege('api.example.com') AS set_role_self_ok;

SELECT host, privilege, status
FROM sys.user_network_acl_privileges
WHERE host IN ('*.example.com', 'blocked.example.com') AND privilege = 'connect'
ORDER BY host;

BEGIN
	dbms_network_acl_admin.enforce_host_privilege('api.example.com');
	RAISE NOTICE 'alice_enforce_ok';
END;
/

\set VERBOSITY terse

-- Denied host raises ORA-24247
BEGIN
	dbms_network_acl_admin.enforce_host_privilege('blocked.example.com');
END;
/

-- Non-superuser cannot mutate ACLs (ORA-01031)
BEGIN
	dbms_network_acl_admin.create_acl('/sys/acls/unauth.xml', 'x', 'regress_acl_alice', TRUE, 'connect');
END;
/

-- Non-superuser cannot probe another user's ACL privileges (ORA-01031)
SELECT dbms_network_acl_admin.check_host_privilege('api.example.com', NULL, 'regress_acl_bob', 'connect');

-- Non-superuser cannot read DBA views
SELECT count(*) FROM sys.dba_network_acls;

RESET ROLE;

-- 5. Validation errors (duplicate ACL, invalid privilege, bad CIDR, overlapping port range, resolve+port, blank selector)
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
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_basic.xml', 'smtp.internal.test', 90, 100);
END;
/
BEGIN
	dbms_network_acl_admin.append_host_ace('smtp.internal.test', 443, 443, 'regress_acl_bob', TRUE, 'resolve');
END;
/
BEGIN
	dbms_network_acl_admin.delete_privilege('/sys/acls/regress_basic.xml', 'regress_acl_role', TRUE, '   ');
END;
/
BEGIN
	dbms_network_acl_admin.assign_acl('/sys/acls/regress_basic.xml', '999.*');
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
	dbms_network_acl_admin.remove_host_ace('smtp.internal.test', 80, 90, 'regress_acl_bob', FALSE, 'connect', TRUE);
	dbms_network_acl_admin.remove_host_ace('expired.internal.test', NULL, NULL, 'regress_acl_bob', TRUE, 'connect', TRUE);
	dbms_network_acl_admin.remove_host_ace('future.internal.test', NULL, NULL, 'regress_acl_bob', TRUE, 'connect', TRUE);
	dbms_network_acl_admin.remove_host_ace('active.internal.test', NULL, NULL, 'regress_acl_bob', TRUE, 'connect', TRUE);
	dbms_network_acl_admin.remove_host_ace('inv.internal.test', NULL, NULL, ROW('regress_acl_bob', TRUE, ARRAY['connect'], NULL, NULL, TRUE)::sys.xs_ace_type, TRUE);
	dbms_network_acl_admin.remove_host_ace('shared-a.test', NULL, NULL, 'regress_acl_role', NULL, NULL, TRUE);
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_basic.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_wild.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_dom.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_exact.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_cidr8.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_cidr16.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_ipwild.xml');
	dbms_network_acl_admin.drop_acl('/sys/acls/regress_ipv6.xml');
END;
/

SELECT count(*) AS remaining_acls FROM sys.dba_network_acls;
SELECT count(*) AS remaining_privs FROM sys.dba_network_acl_privileges;

DROP USER regress_acl_alice;
DROP USER "Regress_Acl_Alice";
DROP USER regress_acl_bob;
DROP ROLE regress_acl_role;
