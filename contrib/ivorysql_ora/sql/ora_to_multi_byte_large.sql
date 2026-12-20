-- Opt-in UTF8 test.  Each statement may need several hundred MiB.
-- The worst-case growth estimate exceeds MaxAllocSize for 256 MiB of input.
\pset format unaligned
SELECT octet_length(sys.to_multi_byte(repeat(chr(9), 268435456))) AS unchanged_bytes;
SELECT octet_length(sys.to_multi_byte(repeat(chr(9), 268435455) || 'A')) AS expanded_bytes;

-- 357913942 fullwidth characters need 1073741826 bytes before the header.
\set VERBOSITY sqlstate
SELECT octet_length(sys.to_multi_byte(repeat('A', 357913942)));
