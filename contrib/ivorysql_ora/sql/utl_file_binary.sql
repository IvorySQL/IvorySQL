-- Test byte streams independently of text-mode newline translation.
\pset format unaligned
\pset tuples_only on
INSERT INTO sys.utl_file_directory(dirname, dir)
VALUES ('binary_dir', current_setting('data_directory'));

-- Include NUL, a single LF, a CR/LF pair and non-UTF8 bytes.  An autoflush
-- must make the bytes visible through a different file descriptor.
DECLARE
    f utl_file.file_type;
    bytes bytea;
    present boolean;
    file_size number;
    block_size integer;
BEGIN
    f := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', 'wB');
    RAISE NOTICE 'write mode %, datatype %, open %',
        f.byte_mode, f.datatype, utl_file.is_open(f);
    utl_file.put_raw(f, decode('000a0d0a1aff80', 'hex'), true);
    bytes := pg_read_binary_file('utl_file_bytes.dat');
    RAISE NOTICE 'flushed %, position %', encode(bytes, 'hex'), utl_file.fgetpos(f);

    utl_file.fseek(f, 2, NULL);
    utl_file.put_raw(f, decode('8182', 'hex'));
    utl_file.fflush(f);
    RAISE NOTICE 'after overwrite %', utl_file.fgetpos(f);
    utl_file.fclose(f);

    utl_file.fgetattr('binary_dir', 'utl_file_bytes.dat', present, file_size, block_size);
    RAISE NOTICE 'present %, size %', present, file_size;
END;
/
SELECT encode(pg_read_binary_file('utl_file_bytes.dat'), 'hex');

-- Appending must preserve the original bytes even after a seek.
DECLARE
    f utl_file.file_type;
BEGIN
    f := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', 'AB');
    RAISE NOTICE 'append mode %', f.byte_mode;
    utl_file.fseek(f, 0, NULL);
    utl_file.put_raw(f, decode('0a00', 'hex'));
    utl_file.fclose(f);
END;
/
SELECT encode(pg_read_binary_file('utl_file_bytes.dat'), 'hex');

-- A text read must not consume the first byte, even when the caller
-- changes the public record.  Positioning is still allowed in byte mode.
DECLARE
    f utl_file.file_type;
    line text;
BEGIN
    f := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', 'rb');
    RAISE NOTICE 'read mode %, initial position %', f.byte_mode, utl_file.fgetpos(f);
    f.byte_mode := false;
    BEGIN
        utl_file.get_line(f, line);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'get_line %, position %', sqlerrm, utl_file.fgetpos(f);
    END;
    utl_file.fseek(f, 6, NULL);
    utl_file.fseek(f, NULL, -3);
    BEGIN
        utl_file.get_line_nchar(f, line, 1);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'get_line_nchar %, position %', sqlerrm, utl_file.fgetpos(f);
    END;
    BEGIN
        utl_file.put_raw(f, decode('01', 'hex'));
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'write to rb %, position %', sqlerrm, utl_file.fgetpos(f);
    END;
    utl_file.fclose(f);
END;
/

-- None of the text paths may emit even part of a line.  Exercise the C
-- entry points as well as the package and verify subsequent raw writes.
DECLARE
    f utl_file.file_type;
BEGIN
    f := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', 'wb');
    RAISE NOTICE 'truncated size %', length(pg_read_binary_file('utl_file_bytes.dat'));
    BEGIN
        utl_file.put(f, 'x');
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'put %', sqlerrm;
    END;
    BEGIN
        utl_file.put_line(f, 'line', true);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'put_line %', sqlerrm;
    END;
    BEGIN
        utl_file.put_line_nchar(f, 'wide');
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'put_line_nchar %', sqlerrm;
    END;
    BEGIN
        utl_file.putf(f, 'value=%s', '123');
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'putf %', sqlerrm;
    END;
    BEGIN
        utl_file.new_line(f, 2);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'new_line %', sqlerrm;
    END;
    BEGIN
        PERFORM sys.ora_utl_file_put(f.id, 'direct');
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'direct put %', sqlerrm;
    END;
    RAISE NOTICE 'after errors %', utl_file.fgetpos(f);
    utl_file.put_raw(f, decode('00ff0d0a', 'hex'));
    utl_file.fclose(f);
END;
/
SELECT encode(pg_read_binary_file('utl_file_bytes.dat'), 'hex');

-- Reject invalid suffixes, stdio update flags and encoding-specific opens
-- before they can truncate the file.
DECLARE
    f utl_file.file_type;
    bad_mode text;
BEGIN
    FOR bad_mode IN SELECT unnest(ARRAY['b', 'bb', 'bw', 'wt', 'w+', 'wb+', 'wb '])
    LOOP
        BEGIN
            f := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', bad_mode);
            utl_file.fclose(f);
        EXCEPTION WHEN OTHERS THEN
            RAISE NOTICE 'mode [%] %', bad_mode, sqlerrm;
        END;
    END LOOP;
    BEGIN
        f := utl_file.fopen_nchar('binary_dir', 'utl_file_bytes.dat', 'WB');
        utl_file.fclose(f);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'fopen_nchar %', sqlerrm;
    END;
    BEGIN
        f := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', 'wb', 0);
        utl_file.fclose(f);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'invalid max_linesize %', sqlerrm;
    END;
END;
/
SELECT encode(pg_read_binary_file('utl_file_bytes.dat'), 'hex');

-- AB creates a missing file.  Interleave byte and text handles, then
-- reuse slots after FCLOSE_ALL and check stale IDs remain invalid.
DECLARE
    b utl_file.file_type;
    t utl_file.file_type;
    saved_id integer;
    line text;
BEGIN
    utl_file.fremove('binary_dir', 'utl_file_bytes.dat');
    b := utl_file.fopen('binary_dir', 'utl_file_bytes.dat', 'ab');
    saved_id := b.id;
    t := utl_file.fopen('binary_dir', 'utl_file_text.dat', 'w');
    RAISE NOTICE 'concurrent modes %, %', b.byte_mode, t.byte_mode;
    utl_file.put_raw(b, decode('ff00', 'hex'));
    utl_file.put_line(t, 'text');
    utl_file.fclose_all();

    t := utl_file.fopen_nchar('binary_dir', 'utl_file_text.dat', 'r');
    RAISE NOTICE 'reused mode %, datatype %', t.byte_mode, t.datatype;
    utl_file.get_line_nchar(t, line);
    RAISE NOTICE 'text line %', line;
    BEGIN
        PERFORM sys.ora_utl_file_put_raw(saved_id, decode('aa', 'hex'), true);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'stale handle %', sqlerrm;
    END;
    utl_file.fclose(t);
    utl_file.fremove('binary_dir', 'utl_file_text.dat');
END;
/
SELECT encode(pg_read_binary_file('utl_file_bytes.dat'), 'hex');
SELECT sys.ora_utl_file_fremove('binary_dir', 'utl_file_bytes.dat') AS removed \gset
DELETE FROM sys.utl_file_directory WHERE dirname = 'binary_dir';
\pset tuples_only off
\pset format aligned
