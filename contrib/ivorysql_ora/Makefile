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
	src/merge/ora_merge.o \
	src/sysview/sysview_functions.o \
	src/xml_functions/ora_xml_functions.o

EXTENSION = ivorysql_ora

# SQL(s) which need to be generated only if which is specified here.
DATA_built = ivorysql_ora--1.0.sql ivorysql_ora--1.0--1.1.sql ivorysql_ora--1.1--1.2.sql

all: gensql

install: install-data

clean: cleansql

# SQL(s) merge using perl
gensql: gensql.pl
	$(PERL) $< gcc_build $(patsubst ivorysql_ora--%.sql, %, $(DATA_built))

# gensql runs on every build and writes in the build directory.
$(DATA_built): gensql ;

# Preload the compatible oracle misc sql script
install-data:
	$(INSTALL_DATA) $(srcdir)/preload_ora_misc.sql '$(DESTDIR)$(datadir)/preload_ora_misc.sql'

# Clean the generated SQL(s).
cleansql:
	rm -f $(DATA_built)

# REGRESS_OPTS mainly used for installcheck or debug.
#REGRESS_OPTS = --port=1521
ORA_REGRESS = \
	ora_character \
	ora_datetime \
	ora_interval \
	ora_number \
	ora_number_output \
	ora_to_number_hex \
	ora_binary_float \
	ora_binary_double \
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
	ora_merge \
	datatype_and_func_bugs \
	ora_sysview \
	ora_arguments \
	ora_like_operator \
	ora_like_char \
	ora_like_bigint \
	ora_xml_functions \
	ora_dbms_output

SHLIB_LINK += -lxml2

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



