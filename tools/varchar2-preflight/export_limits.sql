\set ON_ERROR_STOP on
SELECT json_build_object(
    'version', 1,
    'encoding', current_setting('server_encoding'),
    'schema', ns.nspname,
    'table', rel.relname,
    'columns', coalesce((
        SELECT json_agg(json_build_object(
            'name', attr.attname,
            'unit', CASE typ.typname WHEN 'oravarcharbyte' THEN 'BYTE' ELSE 'CHAR' END,
            'limit', attr.atttypmod - 4
        ) ORDER BY attr.attnum)
        FROM pg_catalog.pg_attribute attr
        JOIN pg_catalog.pg_type typ ON typ.oid = attr.atttypid
        JOIN pg_catalog.pg_namespace tn ON tn.oid = typ.typnamespace
        WHERE attr.attrelid = rel.oid AND attr.attnum > 0 AND NOT attr.attisdropped
          AND tn.nspname = 'sys' AND typ.typname IN ('oravarcharbyte', 'oravarcharchar')
          AND attr.atttypmod > 4
    ), '[]'::json)
)::text
FROM pg_catalog.pg_class rel
JOIN pg_catalog.pg_namespace ns ON ns.oid = rel.relnamespace
WHERE ns.nspname = :'schema' AND rel.relname = :'table'
  AND rel.relkind IN ('r', 'p');
