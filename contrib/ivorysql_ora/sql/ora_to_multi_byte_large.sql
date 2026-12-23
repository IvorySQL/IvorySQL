-- Opt-in UTF8 test.  Each statement may need several hundred MiB.
-- The worst-case growth estimate exceeds MaxAllocSize for 256 MiB of input.
\pset format unaligned
-- Materialize each conversion once and check the entire result byte for byte.
WITH converted AS MATERIALIZED (
    SELECT sys.to_multi_byte(repeat(chr(9), 268435456)) AS val
)
SELECT octet_length(val) AS unchanged_bytes,
       val = repeat(chr(9), 268435456) AS unchanged_ok
FROM converted;

WITH converted AS MATERIALIZED (
    SELECT sys.to_multi_byte(repeat(chr(9), 268435455) || 'A') AS val
)
SELECT octet_length(val) AS expanded_bytes,
       val = (repeat(chr(9), 268435455) || 'Ａ') AS expanded_ok
FROM converted;

-- 357913942 fullwidth characters need 1073741826 bytes before the header.
\set VERBOSITY sqlstate
SELECT octet_length(sys.to_multi_byte(repeat('A', 357913942)));
