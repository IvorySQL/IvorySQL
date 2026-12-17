# IvorySQL VARCHAR2 迁移预检

在把 CSV 导入 UTF8 IvorySQL 前，用目标表**实际声明的长度语义**检查数据。比如“北京”在 UTF-8 中占 6 字节：可以放进 `VARCHAR2(4 CHAR)`，却不能放进 `VARCHAR2(4 BYTE)`。本工具报告整批数据中受影响的记录和列，便于迁移团队决定修数据还是改目标表；不替用户截断原始数据。

## 试运行

在本目录执行（Python 3.8+，仅标准库）：

```powershell
python preflight.py example/limits.json example/shipment.csv
python -m unittest -v
```

示例有 3 条记录，第 2 条 `region_code` 为 6 字节，上限 4；第 3 条 `label` 为 10 个字符，上限 4。预期报告 `affected_records=2`、`violations=2`，命令返回 1。

## 检查自己的文件

1. 用 `psql` 连接目标 IvorySQL 的 PostgreSQL 兼容端口，设置 `PGHOST`、`PGPORT`、`PGDATABASE`、`PGUSER` 等连接参数。对目标库只执行系统目录查询，不读取业务表。表名和模式名传入目录中实际存储的大小写。
2. 导出并检查清单，然后运行下列命令。推荐 `-o` 而非 PowerShell 重定向，避免意外写入 UTF-16。表不存在时导出文件为空，检查器会报错，不会判为通过。

```powershell
$env:PGCLIENTENCODING = "UTF8"
psql -XqAt -v schema=public -v table=shipment -f export_limits.sql -o shipment-limits.json
python preflight.py shipment-limits.json shipment.csv --samples 10
```

导出脚本读取 `pg_attribute` 与 `pg_type`，区分 `sys.oravarcharbyte` 和 `sys.oravarcharchar`，并从 `atttypmod` 减去 4 字节头部得到声明长度。不依赖当前会话 `NLS_LENGTH_SEMANTICS`。目标 DDL 变化后应重新导出。

CSV 必须是 UTF-8（可带 BOM）、逗号分隔、双引号转义、首行为唯一列名。允许列重排和额外列，清单内的列必须全部存在。按记录流式扫描；内存随最大记录、列数及示例数增长，不随总记录数增长。`record` 从首条数据记为 1；`end_line` 为包含表头在内的物理结束行，适用于字段内换行。

| 退出码 | 含义 |
| --- | --- |
| 0 | 扫描完整，受检列无长度超限 |
| 1 | 扫描完整，发现长度超限 |
| 2 | 输入、编码、清单或参数错误，不能据此放行 |

成功扫描时标准输出为 JSON，包含各列超限次数、去重后的受影响记录数和有限数量的位置示例。报告不记录字段原文；`--samples 0` 仅保留汇总。长度包括尾部空格；不做 Unicode 归一化。

**边界：**只检查上述两种直接类型、有长度限定的列。不检查域、其他数据类型、约束、NUL、默认值、触发器或写入权限；不模拟显式强制转换及自定义 NULL 标记。结果为 0 不代表整份文件一定能导入。

## 真库对照

有可供测试的 UTF8 IvorySQL 实例及 `psql` 后，设置上述连接环境变量并运行：

```powershell
$env:IVORYSQL_LIVE_TEST = "1"
python -m unittest -v test_preflight.LiveTest
```

该测试在事务内创建临时表并使用实际导出脚本，比较三组数据的预检结果与数据库赋值结果，最后回滚。默认离线测试不需要数据库，真库用例标记为跳过。
