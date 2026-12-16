-- Test Oracle-compatible UTL_INADDR package (#1055)
SET IVORYSQL.COMPATIBLE_MODE TO ORACLE;
SET IVORYSQL.IDENTIFIER_CASE_SWITCH = INTERCHANGE;

\pset format unaligned

-- Numeric IPv4 and IPv6 addresses resolve deterministically
SELECT utl_inaddr.get_host_address('127.0.0.1') AS ipv4_loopback;
SELECT utl_inaddr.get_host_address('::1') AS ipv6_loopback;
SELECT utl_inaddr.get_host_address(host => '127.0.0.1') AS named_param_ipv4;

-- Localhost resolves to a loopback address
SELECT utl_inaddr.get_host_address('localhost') IN ('127.0.0.1', '::1') AS localhost_ok;

-- Omitted, NULL, or empty host resolves local host address (non-empty)
SELECT length(utl_inaddr.get_host_address()) > 0 AS default_addr_ok;
SELECT length(utl_inaddr.get_host_address(NULL)) > 0 AS null_addr_ok;
SELECT length(utl_inaddr.get_host_address('')) > 0 AS empty_addr_ok;

-- Omitted, NULL, or empty IP returns local host name (non-empty)
SELECT length(utl_inaddr.get_host_name()) > 0 AS default_name_ok;
SELECT length(utl_inaddr.get_host_name(NULL)) > 0 AS null_name_ok;
SELECT length(utl_inaddr.get_host_name('')) > 0 AS empty_name_ok;

-- Explicit loopback IP reverse lookup (including named parameter)
SELECT length(utl_inaddr.get_host_name(ip => '127.0.0.1')) > 0 AND utl_inaddr.get_host_name(ip => '127.0.0.1') <> '127.0.0.1' AS reverse_loopback_ok;

-- Invalid host / non-IP inputs raise ORA-29257
\set VERBOSITY terse
SELECT utl_inaddr.get_host_address('invalid.host.ivorysql.invalid');
SELECT utl_inaddr.get_host_name('not-an-ip-address');
\set VERBOSITY default

-- Ordinary non-superuser role can execute UTL_INADDR (GRANT EXECUTE TO PUBLIC)
CREATE USER regress_utl_inaddr_user;
SET SESSION AUTHORIZATION regress_utl_inaddr_user;
SELECT utl_inaddr.get_host_address('127.0.0.1') AS public_exec_ok;
RESET SESSION AUTHORIZATION;
DROP USER regress_utl_inaddr_user;
