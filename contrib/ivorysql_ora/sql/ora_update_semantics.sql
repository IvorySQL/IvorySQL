--
-- ALTER EXTENSION ivorysql_ora UPDATE must not depend on the
-- nls_length_semantics of the updating session: VARCHAR2 resolves to a
-- different type under BYTE and CHAR semantics, so the update script must
-- not look up 1.0 objects by re-parsing "varchar2".
--
SELECT current_database() AS orig_db \gset

-- installed with BYTE semantics, updated with CHAR semantics
CREATE DATABASE regress_ora_update_byte TEMPLATE template0;
\c regress_ora_update_byte
SET client_min_messages = warning;
DROP EXTENSION ivorysql_ora CASCADE;
SET nls_length_semantics = byte;
CREATE EXTENSION ivorysql_ora VERSION '1.0';
SET nls_length_semantics = char;
ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
RESET client_min_messages;
SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora';
-- the 1.0 VARCHAR2 signature keeps its type and accepts a NULL match_param
SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) AS arg_type, p.proisstrict
FROM pg_proc p
JOIN pg_type t ON t.oid = p.proargtypes[0]
JOIN pg_namespace n ON n.oid = t.typnamespace
WHERE p.pronamespace = 'sys'::regnamespace
  AND p.proname = 'regexp_like' AND p.pronargs = 3
ORDER BY 1;
SELECT regexp_like('abc'::varchar2(10), 'B'::varchar2(10), NULL::varchar2(10)) AS null_flags;

-- installed with CHAR semantics, updated with BYTE semantics
CREATE DATABASE regress_ora_update_char TEMPLATE template0;
\c regress_ora_update_char
SET client_min_messages = warning;
DROP EXTENSION ivorysql_ora CASCADE;
SET nls_length_semantics = char;
CREATE EXTENSION ivorysql_ora VERSION '1.0';
SET nls_length_semantics = byte;
ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
RESET client_min_messages;
SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora';
SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) AS arg_type, p.proisstrict
FROM pg_proc p
JOIN pg_type t ON t.oid = p.proargtypes[0]
JOIN pg_namespace n ON n.oid = t.typnamespace
WHERE p.pronamespace = 'sys'::regnamespace
  AND p.proname = 'regexp_like' AND p.pronargs = 3
ORDER BY 1;

\c :orig_db
DROP DATABASE regress_ora_update_byte;
DROP DATABASE regress_ora_update_char;
