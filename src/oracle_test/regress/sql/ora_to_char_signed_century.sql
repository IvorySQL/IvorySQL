--
-- ORA_TO_CHAR_SIGNED_CENTURY
-- Oracle-compatible SCC (signed century) format element
--
-- Oracle prefixes the century with a space for AD dates and with '-' for BC
-- dates.  FM does not suppress that sign position.
--
SELECT TO_CHAR(DATE '2024-02-29', 'SCC') AS ad,
       TO_CHAR(DATE '0001-01-01', 'SCC') AS first_year;

SELECT TO_CHAR(DATE '-0044-03-15', 'SCC') AS bc,
       TO_CHAR(DATE '-4712-01-01', 'SCC') AS bc_old;

-- the sign position is not affected by FM
SELECT TO_CHAR(DATE '2024-02-29', 'FMSCC') AS fm;

-- CC itself keeps the unsigned output
SELECT TO_CHAR(DATE '2024-02-29', 'CC') AS unsigned_cc;

-- combined with other elements
SELECT TO_CHAR(DATE '2024-02-29', 'YYYY SCC') AS combined;
-- lowercase alias behaves the same
SELECT TO_CHAR(DATE '2024-02-29', 'scc') AS ad_lower;
SELECT TO_CHAR(DATE '-0044-03-15', 'scc') AS bc_lower;

-- unsigned CC for a BC date keeps the plain negative output
SELECT TO_CHAR(DATE '-0044-03-15', 'CC') AS bc_unsigned;

-- year 9999 lies in century 100 (no zero padding branch)
SELECT TO_CHAR(DATE '9999-12-31', 'SCC') AS century_100;

-- FM removes the zero padding but not the sign position
SELECT TO_CHAR(DATE '0050-01-01', 'SCC') AS ad_padded,
       TO_CHAR(DATE '0050-01-01', 'FMSCC') AS ad_fm;

-- the ordinal suffix works like it does for CC
SELECT TO_CHAR(DATE '2024-02-29', 'SCCth') AS ord_lower,
       TO_CHAR(DATE '2024-02-29', 'SCCTH') AS ord_upper;

-- SCC is recognized by TO_DATE; the century applies to a 2-digit year
SELECT TO_CHAR(TO_DATE('21 24-02-29', 'SCC YY-MM-DD'), 'YYYY-MM-DD') AS from_char;
-- the '-' sign position marks a BC century
SELECT TO_CHAR(TO_DATE('-21 24-01-01', 'SCC YY-MM-DD'), 'YYYY-MM-DD BC') AS from_char_bc;
-- the century reads at most two digits despite the 3-character keyword
SELECT TO_CHAR(TO_DATE('212024', 'SCCYYYY'), 'YYYY') AS from_char_tight;

-- in PostgreSQL-compatible mode the token keeps its historical meaning
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(DATE '2024-02-29', 'SCC') AS pg_upper,
       TO_CHAR(DATE '2024-02-29', 'scc') AS pg_lower;
RESET ivorysql.compatible_mode;
