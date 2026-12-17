# The same quoted name can resolve to different objects in two sessions.
# All DDL uses normal folding to establish the catalog names explicitly.
setup
{
  SET ivorysql.enable_case_switch = true;
  SET ivorysql.identifier_case_switch = normal;
  CREATE TABLE "pair" (n int);
  CREATE TABLE "PAIR" (n int);
  INSERT INTO "pair" VALUES (10);
  INSERT INTO "PAIR" VALUES (20);
}
teardown
{
  SET ivorysql.identifier_case_switch = normal;
  DROP TABLE "pair", "PAIR";
}

session s1
setup { SET ivorysql.enable_case_switch = true; SET ivorysql.identifier_case_switch = normal; }
step read_normal { SELECT n FROM "PAIR"; }
step lower_local { SELECT n FROM "pair"; }

session s2
setup { SET ivorysql.enable_case_switch = true; SET ivorysql.identifier_case_switch = interchange; }
step read_swapped { SELECT n FROM "PAIR"; }
step update_swapped { UPDATE "PAIR" SET n = 11; }

permutation read_normal read_swapped update_swapped lower_local read_normal
