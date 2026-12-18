# CREATE INDEX ONLINE waits for an earlier writer. A newly arriving writer
# can finish while the old transaction is still open.
setup { CREATE TABLE online_orders (id int); }
teardown { DROP TABLE online_orders; }

session writer
step begin_write { BEGIN; INSERT INTO online_orders VALUES (1); }
step end_write { COMMIT; }

session builder
step build_index { CREATE UNIQUE INDEX online_orders_idx ON online_orders (id) ONLINE; }
step check_index {
  SELECT indisvalid FROM pg_index WHERE indexrelid = 'online_orders_idx'::regclass;
}

session newcomer
step insert_new { INSERT INTO online_orders VALUES (2); }
step check_rows { SELECT id FROM online_orders ORDER BY id; }

permutation begin_write build_index insert_new end_write check_index check_rows
