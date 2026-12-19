-- GB18030 can encode ASCII letters and digits inside a single character.
\set saved_db :DBNAME
CREATE DATABASE regress_case_gb18030 TEMPLATE template0 ENCODING 'GB18030'
    LOCALE_PROVIDER libc LOCALE 'C';
\connect regress_case_gb18030
\pset format unaligned
-- U+4E04 = 81 41 and U+4E64 = 81 61.  Case conversion must not merge them.
SELECT count(DISTINCT c) AS originals, count(DISTINCT lower(c)) AS lowered,
       count(DISTINCT upper(c)) AS uppered, count(DISTINCT initcap(c)) AS titled
FROM (VALUES (U&'\4E04'::text), (U&'\4E64'::text)) t(c);
-- Fold real ASCII letters on both sides.  A four-byte character (U+0080)
-- also ends in an ASCII digit, which must not start a word for initcap.
SELECT lower(U&'A\4E04X') = U&'a\4E04x' AS lower_ok,
       upper(U&'a\4E64x') = U&'A\4E64X' AS upper_ok,
       initcap(U&'hI\4E64aBc\0080xY') = U&'Hi\4E64Abc\0080Xy' AS initcap_ok;
\connect :saved_db
DROP DATABASE regress_case_gb18030;
