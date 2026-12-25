--
-- Tests for DBMS_OUTPUT package
--
-- Design: Every PUT operation is verified by corresponding GET operation
-- to ensure content is properly buffered and retrieved.
--

-- =============================================================================
-- Section 1: Basic PUT_LINE and GET_LINE
-- =============================================================================

-- Test 1.1: Simple PUT_LINE verified by GET_LINE
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Hello, World!');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 1.1 - Line: [%], Status: %', line, status;
END;
/

-- Test 1.2: Multiple PUT_LINE calls verified by GET_LINES
DECLARE
    lines TEXT[];
    numlines INTEGER := 10;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('First line');
    dbms_output.put_line('Second line');
    dbms_output.put_line('Third line');
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 1.2 - Retrieved % lines', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  Line %: [%]', i, lines[i];
    END LOOP;
END;
/

-- Test 1.3: Empty string handling
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 1.3 - Empty string: [%], Status: %', line, status;
END;
/

-- Test 1.4: NULL handling (should output empty line)
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line(NULL);
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 1.4 - NULL input: [%], Status: %', line, status;
END;
/

-- Test 1.5: GET_LINE when buffer is empty (status should be 1)
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    -- Don't put anything
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 1.5 - Empty buffer: Line=[%], Status=%', line, status;
END;
/

-- =============================================================================
-- Section 2: PUT and NEW_LINE
-- =============================================================================

-- Test 2.1: PUT followed by NEW_LINE
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put('First part');
    dbms_output.put(' second part');
    dbms_output.new_line();
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 2.1 - Combined: [%], Status: %', line, status;
END;
/

-- Test 2.2: PUT with NULL (should append nothing)
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put('Before');
    dbms_output.put(NULL);
    dbms_output.put('After');
    dbms_output.new_line();
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 2.2 - PUT with NULL: [%], Status: %', line, status;
END;
/

-- Test 2.3: Multiple PUT calls building one line
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put('A');
    dbms_output.put('B');
    dbms_output.put('C');
    dbms_output.put('D');
    dbms_output.new_line();
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 2.3 - Multiple PUTs: [%], Status: %', line, status;
END;
/

-- Test 2.4: PUT_LINE after PUT (should create two lines)
DECLARE
    lines TEXT[];
    numlines INTEGER := 10;
BEGIN
    dbms_output.enable();
    dbms_output.put('Partial');
    dbms_output.new_line();
    dbms_output.put_line('Complete');
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 2.4 - Retrieved % lines', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  Line %: [%]', i, lines[i];
    END LOOP;
END;
/

-- =============================================================================
-- Section 3: ENABLE and DISABLE behavior
-- =============================================================================

-- Test 3.1: DISABLE prevents output from being buffered
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Before disable');
    dbms_output.disable();
    dbms_output.put_line('During disable - should not appear');
    dbms_output.enable();
    -- Try to get - should only see what was put after re-enable
    dbms_output.put_line('After re-enable');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.1 - After disable/enable cycle: [%], Status: %', line, status;
END;
/

-- Test 3.2: DISABLE clears existing buffer
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('This will be cleared');
    dbms_output.disable();
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.2 - Buffer after disable: [%], Status: %', line, status;
END;
/

-- Test 3.3: Re-ENABLE preserves buffer
-- Full contract: unread lines and pending PUT text are preserved, and the
-- latest size limit is applied to the active buffer.
DECLARE
    line TEXT;
    status INTEGER;
    i INTEGER;
    overflow BOOLEAN := FALSE;
BEGIN
    -- Unread line preserved across re-enable
    dbms_output.enable();
    dbms_output.put_line('First enable content');
    dbms_output.enable();  -- Re-enable should preserve unread output
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.3 - After re-enable: [%], Status: %', line, status;

    -- Pending PUT text preserved across re-enable
    dbms_output.put('Pending PUT');
    dbms_output.enable();  -- Re-enable should preserve partial output
    dbms_output.new_line();
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.3 - Pending PUT preserved: [%], Status: %', line, status;

    -- New size limit enforced: writing past the old 2000-byte limit succeeds
    dbms_output.enable(2000);   -- small limit
    dbms_output.enable(1000000);  -- re-enable with a larger limit
    FOR i IN 1..60 LOOP
        BEGIN
            dbms_output.put_line(rpad('X', 50, 'X'));  -- 50 bytes x 60 = 3000 bytes
        EXCEPTION WHEN OTHERS THEN
            overflow := TRUE;
            EXIT;
        END;
    END LOOP;
    IF overflow THEN
        RAISE NOTICE 'Test 3.3 - New size limit applied: FAILED';
    ELSE
        RAISE NOTICE 'Test 3.3 - New size limit applied: PASSED (3000 bytes written)';
    END IF;

    -- Shrinking the limit below the buffered content: buffered lines stay
    -- readable, and new writes are rejected until the buffer drains
    dbms_output.enable(2000);  -- shrink below the 3000 bytes already buffered
    BEGIN
        dbms_output.put_line('Y');
        RAISE NOTICE 'Test 3.3 - Shrink write: unexpected success';
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Test 3.3 - Shrink write blocked: %', SQLERRM;
    END;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.3 - Shrink keeps buffered: [%], Status: %', line, status;

    -- Drain all remaining buffered lines, checking the count and order
    i := 0;
    LOOP
        dbms_output.get_line(line, status);
        EXIT WHEN status != 0;
        i := i + 1;
        IF line <> rpad('X', 50, 'X') THEN
            RAISE NOTICE 'Test 3.3 - Shrink drain order: unexpected [%]', line;
        END IF;
    END LOOP;
    RAISE NOTICE 'Test 3.3 - Shrink drained: % lines, Status: %', i, status;

    -- Usage is back below the limit: a marker write succeeds and reads back
    dbms_output.put_line('MARKER');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.3 - Shrink resumes writes: [%], Status: %', line, status;
END;
/

-- Test 3.4: Output while disabled is silently ignored
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.disable();
    dbms_output.put_line('Ignored 1');
    dbms_output.put('Ignored 2');
    dbms_output.new_line();
    dbms_output.enable();
    dbms_output.put_line('Visible');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 3.4 - Only visible after enable: [%], Status: %', line, status;
END;
/

-- =============================================================================
-- Section 4: Buffer size limits
-- =============================================================================

-- Test 4.1: Buffer size below minimum (silently clamped to 2000, Oracle behavior)
CALL dbms_output.enable(1000);

-- Test 4.2: Buffer size at minimum (should succeed)
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable(2000);
    dbms_output.put_line('Min buffer works');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 4.2 - Min buffer: [%]', line;
END;
/

-- Test 4.3: Buffer size at maximum (should succeed)
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_line('Max buffer works');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 4.3 - Max buffer: [%]', line;
END;
/

-- Test 4.4: Buffer size above 1000000 (now allowed, no max limit)
CALL dbms_output.enable(1000001);

-- Test 4.5: NULL buffer size uses unlimited (starts at 20000, grows dynamically)
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable(NULL);
    dbms_output.put_line('NULL buffer uses max');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 4.5 - NULL buffer: [%]', line;
END;
/

-- =============================================================================
-- Section 5: Buffer overflow
-- =============================================================================

-- Test 5.1: Buffer overflow produces error
DECLARE
    overflow_occurred BOOLEAN := FALSE;
    line_count INTEGER := 0;
BEGIN
    dbms_output.enable(2000);  -- Small buffer
    FOR i IN 1..100 LOOP
        BEGIN
            dbms_output.put_line('Buffer test line ' || i || ' with extra padding text');
            line_count := i;
        EXCEPTION WHEN OTHERS THEN
            RAISE NOTICE 'Test 5.1 - Overflow at line %: %', i, SQLERRM;
            overflow_occurred := TRUE;
            EXIT;
        END;
    END LOOP;
    IF NOT overflow_occurred THEN
        RAISE NOTICE 'Test 5.1 - No overflow occurred (unexpected)';
    END IF;
END;
/

-- Test 5.2: User limit honored even after internal buffer expansion
-- Small lines cause internal buffer to expand (2-byte overhead per line)
-- but user-perceived content limit should still be enforced
DECLARE
    v_count INTEGER := 0;
BEGIN
    dbms_output.disable();  -- Ensure a clean buffer: re-ENABLE preserves unread output
    dbms_output.enable(2000);  -- 2000 byte content limit
    -- Write 1-byte lines until overflow
    -- Internal: 1-byte lines need 3 bytes each (2 prefix + 1 data)
    -- Buffer will expand from 2000 to accommodate overhead
    -- But content limit (2000 bytes) should still be enforced
    FOR i IN 1..3000 LOOP
        BEGIN
            dbms_output.put_line('X');
            v_count := i;
        EXCEPTION WHEN OTHERS THEN
            EXIT;
        END;
    END LOOP;
    -- Should write exactly 2000 lines (2000 bytes content)
    IF v_count = 2000 THEN
        RAISE NOTICE 'Test 5.2 - User limit honored after expansion: PASSED (% lines)', v_count;
    ELSE
        RAISE NOTICE 'Test 5.2 - FAILED: expected 2000 lines, got %', v_count;
    END IF;
END;
/

-- =============================================================================
-- Section 6: GET_LINE and GET_LINES behavior
-- =============================================================================

-- Test 6.1: GET_LINE returns lines in order
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.disable();  -- Ensure a clean buffer: re-ENABLE preserves unread output
    dbms_output.enable();
    dbms_output.put_line('Line A');
    dbms_output.put_line('Line B');
    dbms_output.put_line('Line C');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 6.1a - First: [%]', line;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 6.1b - Second: [%]', line;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 6.1c - Third: [%]', line;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 6.1d - Fourth (empty): [%], Status: %', line, status;
END;
/

-- Test 6.2: GET_LINES with numlines larger than available
DECLARE
    lines TEXT[];
    numlines INTEGER := 100;  -- Request more than available
BEGIN
    dbms_output.disable();  -- Ensure a clean buffer: re-ENABLE preserves unread output
    dbms_output.enable();
    dbms_output.put_line('Only');
    dbms_output.put_line('Three');
    dbms_output.put_line('Lines');
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 6.2 - Requested 100, got %', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  Line %: [%]', i, lines[i];
    END LOOP;
END;
/

-- Test 6.3: GET_LINES with numlines smaller than available
DECLARE
    lines TEXT[];
    numlines INTEGER := 2;  -- Request fewer than available
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('One');
    dbms_output.put_line('Two');
    dbms_output.put_line('Three');
    dbms_output.put_line('Four');
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 6.3a - Got % lines with GET_LINES', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  Line %: [%]', i, lines[i];
    END LOOP;
    -- Remaining lines should still be available
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 6.3b - Remaining: [%], Status: %', line, status;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 6.3c - Remaining: [%], Status: %', line, status;
END;
/

-- =============================================================================
-- Section 7: Usage in procedures and functions
-- =============================================================================

-- Test 7.1: Output from procedure
CREATE OR REPLACE PROCEDURE test_output_proc(p_msg TEXT)
AS $$
BEGIN
    dbms_output.put_line('Proc says: ' || p_msg);
END;
$$ LANGUAGE plisql;
/

DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    test_output_proc('Hello from procedure');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 7.1 - From procedure: [%]', line;
END;
/

-- Test 7.2: Output from function (output preserved across call)
CREATE OR REPLACE FUNCTION test_output_func(p_val INTEGER) RETURNS INTEGER
AS $$
BEGIN
    dbms_output.put_line('Func input: ' || p_val);
    dbms_output.put_line('Func output: ' || (p_val * 2));
    RETURN p_val * 2;
END;
$$ LANGUAGE plisql;
/

DECLARE
    result INTEGER;
    lines TEXT[];
    numlines INTEGER := 10;
BEGIN
    dbms_output.enable();
    result := test_output_func(5);
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 7.2 - Function returned: %', result;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  Output %: [%]', i, lines[i];
    END LOOP;
END;
/

-- =============================================================================
-- Section 8: Special cases
-- =============================================================================

-- Test 8.1: Special characters
DECLARE
    lines TEXT[];
    numlines INTEGER := 10;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Tab:	here');
    dbms_output.put_line('Quote: ''single'' "double"');
    dbms_output.put_line('Backslash: \ forward: /');
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 8.1 - Special chars: % lines', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  [%]', lines[i];
    END LOOP;
END;
/

-- Test 8.2: Numeric values via concatenation
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Number: ' || 42);
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 8.2 - Numeric: [%]', line;
END;
/

-- Test 8.3: Very long line
DECLARE
    very_long TEXT := repeat('X', 1000);
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable(10000);
    dbms_output.put_line(very_long);
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 8.3 - Long line length: %', length(line);
END;
/

-- Test 8.4: Exception handling preserves buffer
DECLARE
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Before exception');
    BEGIN
        RAISE EXCEPTION 'Test error';
    EXCEPTION WHEN OTHERS THEN
        dbms_output.put_line('Caught: ' || SQLERRM);
    END;
    dbms_output.put_line('After exception');
    -- Verify all three lines are in buffer
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 8.4a - [%]', line;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 8.4b - [%]', line;
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 8.4c - [%]', line;
END;
/

-- Test 8.5: Nested blocks
DECLARE
    lines TEXT[];
    numlines INTEGER := 10;
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Outer');
    BEGIN
        dbms_output.put_line('Inner 1');
        BEGIN
            dbms_output.put_line('Inner 2');
        END;
    END;
    dbms_output.put_line('Back to outer');
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 8.5 - Nested blocks: % lines', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  [%]', lines[i];
    END LOOP;
END;
/

-- Test 8.6: Loop output
DECLARE
    lines TEXT[];
    numlines INTEGER := 10;
BEGIN
    dbms_output.enable();
    FOR i IN 1..3 LOOP
        dbms_output.put_line('Iteration ' || i);
    END LOOP;
    dbms_output.get_lines(lines, numlines);
    RAISE NOTICE 'Test 8.6 - Loop: % lines', numlines;
    FOR i IN 1..numlines LOOP
        RAISE NOTICE '  [%]', lines[i];
    END LOOP;
END;
/

-- =============================================================================
-- Section 9: Line Length Limit (32767 bytes)
-- =============================================================================
-- Test 9.1: PUT_LINE at exactly 32767 bytes (should succeed)
DECLARE
    long_line TEXT := repeat('X', 32767);
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable(100000);
    dbms_output.put_line(long_line);
    dbms_output.get_line(line, status);
    RAISE NOTICE 'Test 9.1 - Max line (32767 bytes): length=%, Status=%', length(line), status;
END;
/

-- Test 9.2: PUT_LINE exceeding 32767 bytes (should fail with ORU-10028)
DECLARE
    long_line TEXT := repeat('X', 32768);
BEGIN
    dbms_output.enable(100000);
    dbms_output.put_line(long_line);
    RAISE NOTICE 'Test 9.2 - Should not reach here';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Test 9.2 - Line overflow error: %', SQLERRM;
END;
/

-- Test 9.3: PUT accumulating to exceed 32767 bytes (should fail with ORU-10028)
DECLARE
    chunk TEXT := repeat('X', 32767);
BEGIN
    dbms_output.enable(100000);
    dbms_output.put(chunk);
    dbms_output.put('Y');  -- This triggers the overflow
    dbms_output.new_line();
    RAISE NOTICE 'Test 9.3 - Should not reach here';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Test 9.3 - PUT overflow error: %', SQLERRM;
END;
/

-- =============================================================================
-- Section 10: Session Scope (buffer persists across transactions)
-- =============================================================================

-- Test 10.1: Buffer persists after block ends (implicit commit)
-- Write in first block
DO $$
BEGIN
    dbms_output.disable();  -- Ensure a clean buffer: re-ENABLE preserves unread output
    dbms_output.enable(1000000);
    dbms_output.put_line('Written in block 1');
END;
$$;

-- Read in second block (different transaction)
DO $$
DECLARE
    v_line TEXT;
    v_status INTEGER;
BEGIN
    dbms_output.get_line(v_line, v_status);
    IF v_status = 0 THEN
        RAISE NOTICE 'Test 10.1 - Read after commit: [%]', v_line;
    ELSE
        RAISE NOTICE 'Test 10.1 FAILED - Buffer was cleared (status=%)', v_status;
    END IF;
END;
$$;

-- Test 10.2: Multiple blocks accumulate in buffer
DO $$
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_line('Line from block A');
END;
$$;

DO $$
BEGIN
    dbms_output.put_line('Line from block B');
END;
$$;

DO $$
BEGIN
    dbms_output.put_line('Line from block C');
END;
$$;

DO $$
DECLARE
    v_line TEXT;
    v_status INTEGER;
    v_count INTEGER := 0;
BEGIN
    LOOP
        dbms_output.get_line(v_line, v_status);
        EXIT WHEN v_status != 0;
        v_count := v_count + 1;
        RAISE NOTICE 'Test 10.2 - Line %: [%]', v_count, v_line;
    END LOOP;
    RAISE NOTICE 'Test 10.2 - Total lines read: %', v_count;
END;
$$;

-- =============================================================================
-- Section 11: VARCHAR2 Parameter Compatibility (Oracle standard type)
-- =============================================================================

-- Test 11.1: GET_LINE with VARCHAR2 OUT parameter
-- Oracle uses VARCHAR2 for GET_LINE, migrated code commonly uses VARCHAR2 variables
DO $$
DECLARE
    v_line VARCHAR2(32767);
    v_status INTEGER;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_line('VARCHAR2 test line');
    dbms_output.get_line(v_line, v_status);
    IF v_status = 0 THEN
        RAISE NOTICE 'Test 11.1 - VARCHAR2 GET_LINE: [%]', v_line;
    ELSE
        RAISE NOTICE 'Test 11.1 FAILED - status=%', v_status;
    END IF;
END;
$$;

-- Test 11.2: GET_LINES with VARCHAR2[] OUT parameter
DO $$
DECLARE
    v_lines VARCHAR2(32767)[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_line('Line A');
    dbms_output.put_line('Line B');
    dbms_output.get_lines(v_lines, v_numlines);
    IF v_numlines = 2 THEN
        RAISE NOTICE 'Test 11.2 - VARCHAR2[] GET_LINES: % lines', v_numlines;
    ELSE
        RAISE NOTICE 'Test 11.2 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- =============================================================================
-- Section 12: Buffer Space Recycling (Oracle recycles space after GET_LINE)
-- =============================================================================

-- Test 12.1: Buffer space should be recycled after GET_LINE
-- Oracle frees buffer space when lines are read, allowing reuse
DO $$
DECLARE
    v_line TEXT;
    v_status INTEGER;
    v_chunk TEXT := RPAD('X', 50, 'X');  -- 50 byte line
BEGIN
    dbms_output.enable(2000);  -- 2000 byte buffer

    -- Phase 1: Write 30 lines (approx 1500 bytes, within limit)
    FOR i IN 1..30 LOOP
        dbms_output.put_line(v_chunk);
    END LOOP;

    -- Phase 2: Read 20 lines (should free ~1000 bytes)
    FOR i IN 1..20 LOOP
        dbms_output.get_line(v_line, v_status);
    END LOOP;

    -- Phase 3: Write 20 more lines (~1000 bytes)
    -- With recycling: ~500 bytes unread + 1000 new = 1500 bytes (OK)
    -- Without recycling: 1500 + 1000 = 2500 bytes (overflow)
    BEGIN
        FOR i IN 1..20 LOOP
            dbms_output.put_line(v_chunk);
        END LOOP;
        RAISE NOTICE 'Test 12.1 - Buffer recycling: PASSED';
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Test 12.1 - Buffer recycling FAILED: %', SQLERRM;
    END;
END;
$$;

-- =============================================================================
-- Section 13: DISCARD ALL clears DBMS_OUTPUT buffer
-- =============================================================================

-- Test 13.1: DISCARD ALL should clear DBMS_OUTPUT buffer
-- This is important for connection pooling environments (e.g., PgBouncer)
-- to prevent session state leakage between users.
-- Note: ivorysql_ora intercepts DISCARD ALL via ProcessUtility hook and calls ora_dbms_output_reset().
--
-- Test design: We check that after DISCARD ALL, the buffer is NULL (not just empty).
-- If DISCARD ALL properly clears the buffer, get_line returns status=1.
-- If the buffer survives DISCARD ALL, get_line would return the buffered lines.
DO $$
BEGIN
    dbms_output.enable();
    dbms_output.put_line('Line before DISCARD');
    dbms_output.put_line('Should be cleared');
END;
$$;

DISCARD ALL;

-- After DISCARD ALL, buffer should be completely reset (NULL).
-- We intentionally do NOT call enable() here to verify the buffer was cleared.
-- If buffer survived DISCARD ALL, get_line would still return buffered data.
DO $$
DECLARE
    v_line TEXT;
    v_status INTEGER;
BEGIN
    -- Don't call enable() - we want to see if old buffer survived
    dbms_output.get_line(v_line, v_status);
    IF v_status = 1 THEN
        RAISE NOTICE 'Test 13.1 - DISCARD ALL cleared buffer: PASSED (status=1, buffer is NULL)';
    ELSE
        RAISE NOTICE 'Test 13.1 - DISCARD ALL FAILED: buffer not cleared, got [%]', v_line;
    END IF;
END;
$$;

-- =============================================================================
-- Section 14: PUT_LINES(lines, numlines)
-- =============================================================================

-- Test 14.1: PUT_LINES writes only the first numlines entries of a TEXT[] array
DO $$
DECLARE
    v_in TEXT[] := ARRAY['PutLines one', 'PutLines two', 'PutLines three'];
    v_out TEXT[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 2);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 2 THEN
        RAISE NOTICE 'Test 14.1 - PUT_LINES TEXT[]: % lines: [%] [%]',
            v_numlines, v_out[1], v_out[2];
    ELSE
        RAISE NOTICE 'Test 14.1 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- Test 14.2: VARCHAR2[] overload writes every requested line
DO $$
DECLARE
    v_in VARCHAR2(32767)[] := ARRAY['VL one', 'VL two', 'VL three'];
    v_out VARCHAR2(32767)[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 3);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 3 THEN
        RAISE NOTICE 'Test 14.2 - PUT_LINES VARCHAR2[]: % lines: [%] [%] [%]',
            v_numlines, v_out[1], v_out[2], v_out[3];
    ELSE
        RAISE NOTICE 'Test 14.2 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- Test 14.3: zero or NULL numlines writes nothing
DO $$
DECLARE
    v_in TEXT[] := ARRAY['should not appear'];
    v_line TEXT;
    v_status INTEGER;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 0);
    dbms_output.put_lines(v_in, NULL);
    dbms_output.get_line(v_line, v_status);
    IF v_status = 1 THEN
        RAISE NOTICE 'Test 14.3 - PUT_LINES with 0/NULL numlines wrote nothing: PASSED';
    ELSE
        RAISE NOTICE 'Test 14.3 FAILED - got [%]', v_line;
    END IF;
END;
$$;

-- Test 14.4: non-one-based arrays start from their actual lower bound
DO $$
DECLARE
    v_in TEXT[] := '[0:2]={zero based one,zero based two,zero based three}'::text[];
    v_out TEXT[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 2);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 2 THEN
        RAISE NOTICE 'Test 14.4 - PUT_LINES non-one-based: % lines: [%] [%]',
            v_numlines, v_out[1], v_out[2];
    ELSE
        RAISE NOTICE 'Test 14.4 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- Test 14.5: numlines greater than the array length writes only existing entries
DO $$
DECLARE
    v_in TEXT[] := ARRAY['clamped one', 'clamped two'];
    v_out TEXT[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 5);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 2 THEN
        RAISE NOTICE 'Test 14.5 - PUT_LINES numlines > array length: % lines: [%] [%]',
            v_numlines, v_out[1], v_out[2];
    ELSE
        RAISE NOTICE 'Test 14.5 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- Test 14.6: same clamping for the VARCHAR2[] overload
DO $$
DECLARE
    v_in VARCHAR2[] := ARRAY['varchar clamped one', 'varchar clamped two', 'varchar clamped three'];
    v_out VARCHAR2[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 9);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 3 THEN
        RAISE NOTICE 'Test 14.6 - PUT_LINES VARCHAR2[] numlines > array length: % lines: [%] [%] [%]',
            v_numlines, v_out[1], v_out[2], v_out[3];
    ELSE
        RAISE NOTICE 'Test 14.6 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- Test 14.7: largest INTEGER numlines must not overflow the upper bound arithmetic
DO $$
DECLARE
    v_in TEXT[] := ARRAY['max int text line'];
    v_out TEXT[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 2147483647);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 1 THEN
        RAISE NOTICE 'Test 14.7 - PUT_LINES max INTEGER numlines: % line: [%]',
            v_numlines, v_out[1];
    ELSE
        RAISE NOTICE 'Test 14.7 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- Test 14.8: same overflow guard for the VARCHAR2[] overload
DO $$
DECLARE
    v_in VARCHAR2[] := ARRAY['max int varchar line'];
    v_out VARCHAR2[];
    v_numlines INTEGER := 10;
BEGIN
    dbms_output.enable(1000000);
    dbms_output.put_lines(v_in, 2147483647);
    dbms_output.get_lines(v_out, v_numlines);
    IF v_numlines = 1 THEN
        RAISE NOTICE 'Test 14.8 - PUT_LINES VARCHAR2[] max INTEGER numlines: % line: [%]',
            v_numlines, v_out[1];
    ELSE
        RAISE NOTICE 'Test 14.8 FAILED - got % lines', v_numlines;
    END IF;
END;
$$;

-- =============================================================================
-- Cleanup
-- =============================================================================
DROP PROCEDURE test_output_proc;
DROP FUNCTION test_output_func;
