--
-- tests for utl_file package
--

-- insert a few directory objects for testing
insert into sys.utl_file_directory(dirname, dir)
select 'data_directory', current_setting('data_directory');

-- Sequential PUT calls share a 32767-byte budget per open file.
declare
    f UTL_FILE.FILE_TYPE;
    other UTL_FILE.FILE_TYPE;
    failed boolean := false;
    pos number;
begin
    f := utl_file.fopen('data_directory', 'put-budget.txt', 'w', 32767);
    other := utl_file.fopen('data_directory', 'put-budget-other.txt', 'w', 32767);
    utl_file.put(f, repeat('x', 20000));
    utl_file.put(other, repeat('y', 20000));
    utl_file.put(f, repeat('x', 12767));
    begin
        utl_file.put(f, 'x');
    exception when others then
        if sqlerrm <> 'VALUE_ERROR' then
            raise;
        end if;
        failed := true;
    end;
    if not failed or utl_file.fgetpos(f) <> 32767 then
        raise exception 'PUT exceeded the cumulative limit or changed the file';
    end if;
    utl_file.new_line(f, 0);
    failed := false;
    begin
        utl_file.put_line(f, 'x');
    exception when others then
        if sqlerrm <> 'VALUE_ERROR' then
            raise;
        end if;
        failed := true;
    end;
    if not failed or utl_file.fgetpos(f) <> 32767 then
        raise exception 'PUT_LINE exceeded the cumulative limit or changed the file';
    end if;
    utl_file.put(other, repeat('y', 12767));
    utl_file.fseek(other, NULL, 0);
    utl_file.put(other, 'y');
    utl_file.new_line(f);
    utl_file.put(f, 'before line');
    utl_file.put_line(f, ' end');
    utl_file.put(f, repeat('x', 32766) || chr(10));
    utl_file.fflush(f);
    utl_file.put(f, repeat('x', 32767));
    pos := utl_file.fgetpos(f);
    utl_file.putf(f, '%s', 'x');
    utl_file.put(f, repeat('x', 32767));
    if utl_file.fgetpos(f) <> pos + 32768 then
        raise exception 'PUTF did not reset the cumulative PUT limit';
    end if;
    utl_file.fclose(f);
    utl_file.fclose(other);
    f := utl_file.fopen('data_directory', 'put-budget.txt', 'w', 32767);
    utl_file.put(f, repeat('栈', 10922));
    utl_file.put(f, 'x');
    failed := false;
    begin
        utl_file.put(f, 'x');
    exception when others then
        if sqlerrm <> 'VALUE_ERROR' then
            raise;
        end if;
        failed := true;
    end;
    if not failed then
        raise exception 'PUT did not count encoded bytes';
    end if;
    utl_file.fclose(f);
    utl_file.fremove('data_directory', 'put-budget.txt');
    utl_file.fremove('data_directory', 'put-budget-other.txt');
end;
/

-- PUT_RAW counts unflushed bytes per file, including embedded zero bytes.
declare
    f UTL_FILE.FILE_TYPE;
    other UTL_FILE.FILE_TYPE;
    chunk bytea := pg_catalog.decode(repeat('00', 20000), 'hex');
    tail_bytes bytea := pg_catalog.decode(repeat('ab', 12767), 'hex');
begin
    f := utl_file.fopen('data_directory', 'raw-budget.dat', 'w', 32767);
    other := utl_file.fopen('data_directory', 'raw-other.dat', 'w', 32767);
    utl_file.put_raw(f, chunk);
    utl_file.put_raw(other, chunk);
    utl_file.put_raw(f, tail_bytes, false);
    -- The rejected RAW write must not free space for a text write.
    for attempt in 1..2 loop
        begin
            if attempt = 1 then
                utl_file.put_raw(f, pg_catalog.decode('ff', 'hex'));
            else
                utl_file.put(f, 'x');
            end if;
            raise exception 'write exceeded the cumulative PUT limit';
        exception when others then
            if sqlerrm <> 'VALUE_ERROR' then
                raise;
            end if;
        end;
        if utl_file.fgetpos(f) <> 32767 then
            raise exception 'rejected write changed the file position';
        end if;
    end loop;
    utl_file.fflush(f);
    if pg_catalog.pg_read_binary_file('raw-budget.dat') <> chunk || tail_bytes then
        raise exception 'PUT_RAW changed the buffered bytes after an error';
    end if;
    utl_file.put_raw(f, chunk, true);
    utl_file.put_raw(f, chunk);
    utl_file.put_raw(other, tail_bytes);
    if utl_file.fgetpos(f) <> 72767 or utl_file.fgetpos(other) <> 32767 then
        raise exception 'PUT_RAW did not resume after flushing or affected another file';
    end if;
    utl_file.fclose(f);
    utl_file.fclose(other);
    utl_file.fremove('data_directory', 'raw-budget.dat');
    utl_file.fremove('data_directory', 'raw-other.dat');
end;
/

-- test case for fopen with invalid directory object name
declare
    f UTL_FILE.FILE_TYPE;
begin
    -- an invalid directory object name
    f := utl_file.fopen('wrong_directory','regress.txt','a',1024);
end;
/

-- test fopen, put, putf, put_line, new_line, get_line, is_open, fclose, fclose_all
declare
    f UTL_FILE.FILE_TYPE;
    line text;
    i integer;
begin
    f := utl_file.fopen('data_directory', 'regress.txt', 'w');
    raise notice 'f.datatype = %', f.datatype;

    -- data writing
    utl_file.put_line(f, 'abc');
    utl_file.put_line(f, '123'::numeric);
    utl_file.put_line(f, '-----');
    utl_file.new_line(f);
    utl_file.put_line(f, '-----');
    utl_file.new_line(f, 0);
    utl_file.put_line(f, '-----');
    utl_file.new_line(f, 2);
    utl_file.put_line(f, '-----');
    utl_file.put(f, 'a');
    utl_file.put(f, 'b');
    utl_file.new_line(f);
    utl_file.putf(f, '[1=%s, 2=%s, 3=%s, 4=%s, 5=%s]', '1', '2', '3', '4', '5');
    utl_file.new_line(f);
    utl_file.put_line(f, '1234567890');
    utl_file.fclose(f);

    f := utl_file.fopen('data_directory', 'regress.txt', 'r');

    -- data reading
    i := 1;
    utl_file.get_line(f, line);
    while line is not null and i < 11 loop
        raise notice '[%] >>%<<', i, line;
        begin
            utl_file.get_line(f, line);
        exception
            when NO_DATA_FOUND then
                line := null;
        end;
        i:=i+1;

    end loop;

    while line is not null loop
        raise notice '[%] >>%<<', i, line;
        begin
            utl_file.get_line(f, line, 3);
        exception
            when NO_DATA_FOUND then
                line := null;
        end;
        i:=i+1;
    end loop;

    raise notice '>>%<<', line;
    utl_file.fclose(f);

    exception
        when others then
            raise notice 'exception: % ', sqlerrm;
            raise notice 'is_open(f) = %', utl_file.is_open(f);
            utl_file.fclose_all();
            raise notice 'is_open(f) = %', utl_file.is_open(f);
end;
/

-- test fgetattr, fcopy, fremove, frename
declare
    fexists boolean;
    file_length number;
    block_size integer;
begin
    utl_file.fgetattr('data_directory', 'regress.txt', fexists, file_length, block_size);
    raise notice 'fexists = %, file_length = %, block_size = %', fexists, file_length, block_size;
    utl_file.fcopy('data_directory', 'regress.txt', 'data_directory', 'regress2.txt');
    utl_file.fgetattr('data_directory', 'regress2.txt', fexists, file_length, block_size);
    raise notice 'fexists = %, file_length = %, block_size = %', fexists, file_length, block_size;
    utl_file.fremove('data_directory', 'regress2.txt');
    utl_file.fgetattr('data_directory', 'regress2.txt', fexists, file_length, block_size);
    raise notice 'fexists = %, file_length = %, block_size = %', fexists, file_length, block_size;
    utl_file.frename('data_directory', 'regress.txt', 'data_directory', 'regress2.txt', true);
    utl_file.fgetattr('data_directory', 'regress2.txt', fexists, file_length, block_size);
    raise notice 'fexists = %, file_length = %, block_size = %', fexists, file_length, block_size;
end;
/

-- test fflush, fseek
declare
    f UTL_FILE.FILE_TYPE;
    f1 UTL_FILE.FILE_TYPE;
    line text;
    i integer;
    line2_pos integer;
begin
    f := utl_file.fopen('data_directory', 'regressflush.txt', 'w');
    f1 := utl_file.fopen('data_directory', 'regressflush.txt', 'r');

    -- data writing
    for i in 1..5 loop
        utl_file.put_line(f, 'line ' || i::text);
    end loop;

    -- data reading before fflush
    raise notice 'data read before fflush';
    begin
        utl_file.get_line(f1, line);
    exception
        when NO_DATA_FOUND then
            line := null;
    end;
    while line is not null loop
        raise notice '>>%<<', line;
            begin
                utl_file.get_line(f1, line);
            exception
                when NO_DATA_FOUND then
                    line := null;
            end;
    end loop;
    raise notice '>>%<<', line;

    utl_file.fflush(f);

    -- data reading after fflush
    utl_file.fseek(f1, 0, NULL); -- reset offset to 0
    raise notice 'data read after fflush';
    utl_file.get_line(f1, line);
    line2_pos := utl_file.fgetpos(f1); -- after reading line 1, get position
    while line is not null loop
        raise notice '>>%<<', line;
            begin
                utl_file.get_line(f1, line);
            exception
                when NO_DATA_FOUND then
                    line := null;
            end;
    end loop;
    raise notice '>>%<<', line;
    raise notice 'lets print line#2 again';
    utl_file.fseek(f1, line2_pos, NULL); -- seek to line 2 position
    utl_file.get_line(f1, line);
    raise notice '>>%<<', line;
    raise notice 'lets print line#2 again via relative seek';
    utl_file.fseek(f1, NULL, -7); -- move back one fixed "line X\n"
    utl_file.get_line(f1, line);
    raise notice '>>%<<', line;

    utl_file.fclose_all();

    exception
        when others then
            raise notice 'exception: % ', sqlerrm;
            raise notice 'is_open(f) = %', utl_file.is_open(f);
            raise notice 'is_open(f1) = %', utl_file.is_open(f1);
            utl_file.fclose_all();
            raise notice 'is_open(f) = %', utl_file.is_open(f);
            raise notice 'is_open(f1) = %', utl_file.is_open(f1);
end;
/

-- invalid FSEEK offsets must not move the file position
declare
    f UTL_FILE.FILE_TYPE;
    fexists boolean;
    file_length number;
    seek_offset integer;
    block_size integer;
begin
    utl_file.fgetattr('data_directory', 'regressflush.txt',
                      fexists, file_length, block_size);
    seek_offset := file_length;
    f := utl_file.fopen('data_directory', 'regressflush.txt', 'r');

    begin
        utl_file.fseek(f);
    exception
        when others then
            raise notice 'null offsets: %, position: %', sqlerrm,
                         utl_file.fgetpos(f);
    end;

    begin
        utl_file.fseek(f, -1, NULL);
    exception
        when others then
            raise notice 'negative absolute offset: %, position: %', sqlerrm,
                         utl_file.fgetpos(f);
    end;

    begin
        utl_file.fseek(f, seek_offset + 1, NULL);
    exception
        when others then
            raise notice 'absolute offset past EOF: %, position: %', sqlerrm,
                         utl_file.fgetpos(f);
    end;

    begin
        utl_file.fseek(f, NULL, seek_offset + 1);
    exception
        when others then
            raise notice 'relative offset past EOF: %, position: %', sqlerrm,
                         utl_file.fgetpos(f);
    end;

    utl_file.fseek(f, 1, NULL);
    begin
        utl_file.fseek(f, NULL, -2);
    exception
        when others then
            raise notice 'relative offset before start: %, position: %', sqlerrm,
                         utl_file.fgetpos(f);
    end;

    utl_file.fseek(f, seek_offset, NULL);
    raise notice 'offset at EOF accepted: %',
                 utl_file.fgetpos(f) = seek_offset;

    utl_file.fclose(f);
end;
/

-- FSEEK on a write handle must see data that is still buffered
declare
    f UTL_FILE.FILE_TYPE;
begin
    f := utl_file.fopen('data_directory', 'regressseek.txt', 'w');
    utl_file.put_line(f, 'abc');   -- 4 bytes, still in the stdio buffer
    utl_file.fseek(f, NULL, -2);
    raise notice 'buffered relative seek position: %', utl_file.fgetpos(f);
    utl_file.fseek(f, 2, NULL);
    raise notice 'buffered write seek position: %', utl_file.fgetpos(f);
    utl_file.fclose(f);
end;
/

-- GET_LINE raises NO_DATA_FOUND when no text was read because of end of
-- file, including the first read of an empty file; PL/iSQL callers can
-- catch it explicitly (matching Oracle)
declare
    f UTL_FILE.FILE_TYPE;
    line text;
begin
    f := utl_file.fopen('data_directory', 'regress_eof.txt', 'w');
    utl_file.put_line(f, 'first');
    utl_file.put_line(f, 'second');
    utl_file.fclose(f);

    f := utl_file.fopen('data_directory', 'regress_eof.txt', 'r');
    utl_file.get_line(f, line);
    raise notice 'eof-file line1=[%]', line;
    utl_file.get_line(f, line);
    raise notice 'eof-file line2=[%]', line;
    utl_file.get_line(f, line);
    raise notice 'eof-file line3=[%] (not reached)', line;
exception
    when NO_DATA_FOUND then
        raise notice 'caught NO_DATA_FOUND at eof, sqlerrm=[%]', sqlerrm;
    when others then
        raise notice 'unexpected exception: %', sqlerrm;
end;
/

declare
    f UTL_FILE.FILE_TYPE;
    line text;
begin
    f := utl_file.fopen('data_directory', 'regress_empty.txt', 'w');
    utl_file.fclose(f);

    f := utl_file.fopen('data_directory', 'regress_empty.txt', 'r');
    utl_file.get_line(f, line);
    raise notice 'empty-file line=[%] (not reached)', line;
exception
    when NO_DATA_FOUND then
        raise notice 'caught NO_DATA_FOUND on empty file, sqlerrm=[%]', sqlerrm;
end;
/

-- test cases for automatic file closing on session terminated/rollback etc
declare
    f UTL_FILE.FILE_TYPE;
begin
    f := utl_file.fopen('data_directory','regress.txt','a',1024);

    raise notice 'is_open = %', utl_file.is_open(f);
    commit;
    raise notice 'is_open = %', utl_file.is_open(f);
    rollback;
    raise notice 'is_open = %', utl_file.is_open(f);
end;
/


-- test fopen_nchar, put_line_nchar, get_line_nchar, fclose
declare
    f UTL_FILE.FILE_TYPE;
    line text;
    i integer;
begin
    f := utl_file.fopen_nchar('data_directory', 'regress-utf.txt', 'w');
    raise notice 'f.datatype = %', f.datatype;
    -- data writing
    utl_file.put_line_nchar(f, '🚀 Rocket and 💡 Idea');
    utl_file.put_line_nchar(f, ' € / ¥ / ₿');    
    utl_file.put_line_nchar(f, '۱۲۳۴۵۶۷۸۹۰ — Multilingual: مرحبا, 你好, Привет');    
    utl_file.fclose(f);

    f := utl_file.fopen_nchar('data_directory', 'regress-utf.txt', 'r');
    raise notice 'f.datatype = %', f.datatype;

    -- data reading; GET_LINE_NCHAR raises NO_DATA_FOUND at end of file
    -- (Oracle behavior), so the loop terminates on the exception
    begin
        loop
            utl_file.get_line_nchar(f, line);
            raise notice '>>%<<', line;
        end loop;
    exception
        when NO_DATA_FOUND then
            null;
    end;

    utl_file.fclose(f);
end;
/

-- clean up
delete from sys.utl_file_directory where dirname = 'data_directory';
/
