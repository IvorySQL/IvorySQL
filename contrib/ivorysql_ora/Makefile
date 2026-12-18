# contrib/ivorysql_ora/Makefile

MODULE_big = ivorysql_ora

OBJS = \
	$(WIN32RES) \
	src/ivorysql_ora.o \
	src/guc/guc.o	\
	src/datatype/oracharchar.o \
	src/datatype/oracharbyte.o \
	src/datatype/oravarcharchar.o \
	src/datatype/oravarcharbyte.o \
	src/datatype/oradate.o \
	src/datatype/oratimestamp.o \
	src/datatype/oratimestamptz.o \
	src/datatype/oratimestampltz.o \
	src/datatype/yminterval.o \
	src/datatype/dsinterval.o \
	src/datatype/compatible_oracle_precedence.o \
	src/datatype/common_datatypes.o \
	src/datatype/number.o \
	src/datatype/raw_long.o \
	src/datatype/binary_float.o \
	src/datatype/binary_double.o \
	src/builtin_functions/character_datatype_functions.o \
	src/builtin_functions/datetime_datatype_functions.o \
	src/builtin_functions/numeric_datatype_functions.o \
	src/builtin_functions/misc_functions.o \
	src/builtin_packages/dbms_output/dbms_output.o \
	src/builtin_packages/utl_file/utl_file.o \
	src/merge/ora_merge.o \
	src/sysview/sysview_functions.o \
	src/xml_functions/ora_xml_functions.o \
	src/builtin_packages/dbms_utility/dbms_utility.o \
	src/builtin_packages/dbms_lock/dbms_lock.o \
	src/builtin_packages/utl_encode/utl_encode.o \
	src/builtin_packages/utl_url/utl_url.o \
	src/builtin_packages/dbms_session/dbms_session.o \
	src/builtin_packages/dbms_transaction/dbms_transaction.o \
	src/builtin_packages/dbms_random/dbms_random.o \
	src/builtin_packages/utl_match/utl_match.o \
	src/builtin_packages/dbms_scheduler/dbms_scheduler.o \
	src/builtin_packages/dbms_scheduler/scheduler_calendar.o \
	src/builtin_packages/dbms_scheduler/scheduler_launcher.o \
	src/builtin_packages/dbms_scheduler/scheduler_worker.o

EXTENSION = ivorysql_ora

# SQL(s) which need to be generated only if which is specified here.
DATA_built = ivorysql_ora--1.0.sql ivorysql_ora--1.0--1.1.sql ivorysql_ora--1.1--1.2.sql

install: install-data

clean: cleansql

# SQL(s) merge using perl
$(DATA_built): gensql.pl ivorysql_ora_merge_sqls
	$(PERL) $< gcc_build $(patsubst ivorysql_ora--%.sql, %,$@)

# Preload the compatible oracle misc sql script
install-data:
	$(INSTALL_DATA) $(srcdir)/preload_ora_misc.sql '$(DESTDIR)$(datadir)/preload_ora_misc.sql'

# Clean the generated SQL(s).
cleansql:
	rm -f $(DATA_built)

# REGRESS_OPTS mainly used for installcheck or debug.
#REGRESS_OPTS = --port=1521
# The utl_url regression tests exercise multibyte input and charset
# conversions, so pin the test database to UTF8 instead of relying on
# whatever encoding initdb derives from the invoking environment's locale.
ENCODING = UTF8

ORA_REGRESS = \
	ora_character \
	ora_datetime \
	ora_interval \
	ora_number \
	ora_number_output \
	ora_to_number_hex \
	ora_binary_float \
	ora_binary_double \
	ora_nanvl \
	ora_binary_float_format \
	ora_raw_long \
	ora_character_datatype_functions \
	ora_regexp_like \
	ora_regexp_instr \
	ora_replace \
	ora_minmax \
	ora_substr \
	ora_datetime_datatype_functions \
	ora_misc_functions \
	ora_vsize \
	ora_merge \
	datatype_and_func_bugs \
	ora_sysview \
	ora_arguments \
	ora_like_operator \
	ora_like_char \
	ora_like_bigint \
	ora_xml_functions \
	dbms_utility \
	ora_dbms_output \
	ora_ascii \
	ora_stragg \
	dbms_lock \
	utl_file \
	utl_file_putf \
	utl_raw \
	utl_encode \
	utl_url \
	dbms_session \
	dbms_transaction \
	dbms_random \
	utl_match \
	dbms_scheduler

TAP_TESTS = 1

# Include path for plisql.h (needed by dbms_utility)
PG_CPPFLAGS += -I$(top_srcdir)/src/pl/plisql/src

ifdef USE_PGXS
PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)
else
subdir = contrib/ivorysql_ora
top_builddir = ../..
include $(top_builddir)/src/Makefile.global
include $(top_srcdir)/contrib/contrib-global.mk
endif

ifeq ($(with_libxml),yes)
SHLIB_LINK += -lxml2
endif

# gensql.pl concatenates one <module>--<version>.sql file for every module
# named in ivorysql_ora_merge_sqls, so those files are inputs of the
# generated script as well.  Without them an incremental build keeps a stale
# $(DATA_built) after a source edit and then installs an extension script
# that does not match the sources; only a clean build hides the problem.
# Declared here, after the includes above, so that $(srcdir) is available.
ORA_SQL_VERSIONS = $(patsubst ivorysql_ora--%.sql,%,$(DATA_built))
ORA_SQL_SRCS = $(foreach v,$(ORA_SQL_VERSIONS), \
	$(wildcard $(addprefix $(srcdir)/, \
		$(addsuffix --$(v).sql, \
			$(shell cat $(srcdir)/ivorysql_ora_merge_sqls)))))

# Adding or deleting a merged script modifies no existing file, so $(wildcard)
# above would silently drop it from the prerequisites and leave the generated
# script stale.  Depending on the module directories as well covers that case:
# a directory's timestamp changes whenever an entry inside it is created or
# removed, which makes the merge run again with the new set of inputs.
ORA_SQL_DIRS = $(sort $(patsubst %/,%,$(dir $(addprefix $(srcdir)/, \
	$(shell cat $(srcdir)/ivorysql_ora_merge_sqls)))))

$(DATA_built): $(ORA_SQL_SRCS) $(ORA_SQL_DIRS)
