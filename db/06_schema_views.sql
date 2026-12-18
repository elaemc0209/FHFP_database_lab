/* ============================================================
   数据库结构总览视图（辅助工具，不属于作业计划项）
   目标：SQL Server 2016 SP1+（CREATE OR ALTER），本机 SQL Server 2022 实跑
   执行：sqlcmd -S localhost\SQL2022DEV -E -b -d FHFP_DB -f 65001 -I -i db\06_schema_views.sql

   三个视图全部建在系统目录之上，只读、不含业务数据，重跑覆盖：
     dbo.vw_schema_columns       字段级：类型、长度、可空、默认值、PK/FK/UQ、字段注释
     dbo.vw_schema_constraints   约束级：主键、唯一、外键、检查、默认值的完整清单
     dbo.vw_schema_tables        表级：字段数、行数、主键、外键/检查约束/索引数量、表注释
   ============================================================ */

USE FHFP_DB;
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ---------- 1. 字段级清单 ---------- */
CREATE OR ALTER VIEW dbo.vw_schema_columns
AS
SELECT
    s.name                                        AS 架构名,
    t.name                                        AS 表名,
    CAST(ep.value AS NVARCHAR(200))               AS 表说明,
    c.column_id                                   AS 字段序号,
    c.name                                        AS 字段名,
    ty.name                                       AS 数据类型,
    CASE
        WHEN ty.name IN (N'nvarchar', N'nchar')
             THEN CASE WHEN c.max_length = -1 THEN N'max' ELSE CAST(c.max_length / 2 AS NVARCHAR(10)) END
        WHEN ty.name IN (N'varchar', N'char', N'varbinary', N'binary')
             THEN CASE WHEN c.max_length = -1 THEN N'max' ELSE CAST(c.max_length AS NVARCHAR(10)) END
        WHEN ty.name IN (N'decimal', N'numeric')
             THEN CAST(c.precision AS NVARCHAR(3)) + N',' + CAST(c.scale AS NVARCHAR(3))
        WHEN ty.name IN (N'datetime2', N'time', N'datetimeoffset')
             THEN CAST(c.scale AS NVARCHAR(3))
        ELSE N''
    END                                           AS 长度精度,
    CASE c.is_nullable WHEN 1 THEN N'是' ELSE N'否' END                AS 可空,
    CASE c.is_identity WHEN 1 THEN N'是' ELSE N'否' END                AS 自增,
    ISNULL(dc.definition, N'')                    AS 默认值,
    CASE WHEN EXISTS (
            SELECT 1 FROM sys.index_columns ic
            JOIN sys.indexes i ON i.object_id = ic.object_id AND i.index_id = ic.index_id
            WHERE ic.object_id = c.object_id AND ic.column_id = c.column_id AND i.is_primary_key = 1
         ) THEN N'PK' ELSE N'' END                AS 主键,
    CASE WHEN EXISTS (
            SELECT 1 FROM sys.foreign_key_columns fkc
            WHERE fkc.parent_object_id = c.object_id AND fkc.parent_column_id = c.column_id
         ) THEN N'FK' ELSE N'' END                AS 外键,
    CASE WHEN EXISTS (
            SELECT 1 FROM sys.index_columns ic
            JOIN sys.indexes i ON i.object_id = ic.object_id AND i.index_id = ic.index_id
            WHERE ic.object_id = c.object_id AND ic.column_id = c.column_id
              AND i.is_unique = 1 AND i.is_primary_key = 0
         ) THEN N'UQ' ELSE N'' END                AS 唯一,
    ISNULL(cc.definition, N'')                    AS 字段级检查约束,
    CAST(cp.value AS NVARCHAR(200))                AS 字段说明
FROM sys.tables t
JOIN sys.schemas s  ON s.schema_id = t.schema_id
JOIN sys.columns c  ON c.object_id = t.object_id
JOIN sys.types  ty  ON ty.user_type_id = c.user_type_id
OUTER APPLY (SELECT TOP (1) value FROM sys.extended_properties
             WHERE major_id = t.object_id AND minor_id = 0 AND name = N'MS_Description') ep
OUTER APPLY (SELECT TOP (1) definition FROM sys.default_constraints
             WHERE parent_object_id = t.object_id AND parent_column_id = c.column_id) dc0
OUTER APPLY (SELECT CASE
                        WHEN dc0.definition IS NULL THEN NULL
                        WHEN LEN(dc0.definition) > 2
                             AND LEFT(dc0.definition, 1) = N'('
                             AND RIGHT(dc0.definition, 1) = N')'
                        THEN SUBSTRING(dc0.definition, 2, LEN(dc0.definition) - 2)
                        ELSE dc0.definition
                    END AS definition) dc
OUTER APPLY (SELECT TOP (1) definition FROM sys.check_constraints
             WHERE parent_object_id = t.object_id AND parent_column_id = c.column_id) cc
OUTER APPLY (SELECT TOP (1) value FROM sys.extended_properties
             WHERE major_id = t.object_id AND minor_id = c.column_id AND name = N'MS_Description') cp
WHERE t.is_ms_shipped = 0;
GO

/* ---------- 2. 约束级清单 ---------- */
CREATE OR ALTER VIEW dbo.vw_schema_constraints
AS
-- 主键与唯一约束
SELECT N'主键/唯一'                          AS 约束类型,
       s.name                                AS 架构名,
       t.name                                AS 表名,
       kc.name                               AS 约束名,
       STRING_AGG(CAST(c.name AS NVARCHAR(MAX)), N', ')
           WITHIN GROUP (ORDER BY ic.key_ordinal) AS 涉及字段,
       N''                                   AS 引用表,
       N''                                   AS 引用字段,
       CASE kc.type WHEN N'PK' THEN N'主键' WHEN N'UQ' THEN N'唯一' END AS 说明
FROM sys.key_constraints kc
JOIN sys.tables  t ON t.object_id = kc.parent_object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.index_columns ic ON ic.object_id = kc.parent_object_id AND ic.index_id = kc.unique_index_id
JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
GROUP BY s.name, t.name, kc.name, kc.type

UNION ALL
-- 外键：子表字段 → 父表字段
SELECT N'外键',
       s.name,
       t.name,
       fk.name,
       STRING_AGG(CAST(c.name AS NVARCHAR(MAX)), N', ')
           WITHIN GROUP (ORDER BY fkc.constraint_column_id),
       rs.name + N'.' + rt.name,
       STRING_AGG(CAST(rc.name AS NVARCHAR(MAX)), N', ')
           WITHIN GROUP (ORDER BY fkc.constraint_column_id),
       N'引用 ' + rs.name + N'.' + rt.name
FROM sys.foreign_keys fk
JOIN sys.tables  t  ON t.object_id = fk.parent_object_id
JOIN sys.schemas s  ON s.schema_id = t.schema_id
JOIN sys.tables  rt ON rt.object_id = fk.referenced_object_id
JOIN sys.schemas rs ON rs.schema_id = rt.schema_id
JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id
JOIN sys.columns c  ON c.object_id = fkc.parent_object_id AND c.column_id = fkc.parent_column_id
JOIN sys.columns rc ON rc.object_id = fkc.referenced_object_id AND rc.column_id = fkc.referenced_column_id
GROUP BY s.name, t.name, fk.name, rs.name, rt.name

UNION ALL
-- 检查约束：字段级与表级
SELECT N'检查约束',
       s.name,
       t.name,
       ck.name,
       ISNULL(c.name, N'(表级)'),
       N'',
       N'',
       ck.definition
FROM sys.check_constraints ck
JOIN sys.tables  t ON t.object_id = ck.parent_object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
LEFT JOIN sys.columns c ON c.object_id = ck.parent_object_id AND c.column_id = ck.parent_column_id

UNION ALL
-- 默认值
SELECT N'默认值',
       s.name,
       t.name,
       dc.name,
       c.name,
       N'',
       N'',
       dc.definition
FROM sys.default_constraints dc
JOIN sys.tables  t ON t.object_id = dc.parent_object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.columns c ON c.object_id = dc.parent_object_id AND c.column_id = dc.parent_column_id

UNION ALL
-- 过滤唯一索引（部分唯一）：这两个索引没有对应的约束对象，必须单独列出
SELECT N'过滤唯一索引',
       s.name,
       t.name,
       i.name,
       STRING_AGG(CAST(c.name AS NVARCHAR(MAX)), N', ')
           WITHIN GROUP (ORDER BY ic.key_ordinal),
       N'',
       N'',
       N'WHERE ' + i.filter_definition
FROM sys.indexes i
JOIN sys.tables  t ON t.object_id = i.object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
WHERE i.has_filter = 1 AND i.is_hypothetical = 0
GROUP BY s.name, t.name, i.name, i.filter_definition;
GO

/* ---------- 3. 表级总览 ---------- */
CREATE OR ALTER VIEW dbo.vw_schema_tables
AS
SELECT
    s.name                                        AS 架构名,
    t.name                                        AS 表名,
    CAST(ep.value AS NVARCHAR(200))               AS 表说明,
    (SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = t.object_id)          AS 字段数,
    ISNULL(rc.row_count, 0)                       AS 行数,
    ISNULL(pk.pk_cols, N'')                       AS 主键字段,
    (SELECT COUNT(*) FROM sys.foreign_keys fk WHERE fk.parent_object_id = t.object_id)   AS 外键数,
    (SELECT COUNT(*) FROM sys.check_constraints ck WHERE ck.parent_object_id = t.object_id) AS 检查约束数,
    (SELECT COUNT(*) FROM sys.indexes i
     WHERE i.object_id = t.object_id AND i.is_primary_key = 0 AND i.type > 0
       AND i.is_unique = 0)                                                       AS 普通索引数,
    (SELECT COUNT(*) FROM sys.indexes i
     WHERE i.object_id = t.object_id AND i.is_primary_key = 0 AND i.type > 0
       AND i.is_unique = 1)                                                       AS 唯一索引数,
    (SELECT COUNT(*) FROM sys.triggers tr WHERE tr.parent_id = t.object_id)       AS 触发器数
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
OUTER APPLY (SELECT TOP (1) value FROM sys.extended_properties
             WHERE major_id = t.object_id AND minor_id = 0 AND name = N'MS_Description') ep
OUTER APPLY (SELECT SUM(ps.row_count) AS row_count FROM sys.dm_db_partition_stats ps
             WHERE ps.object_id = t.object_id AND ps.index_id IN (0, 1)) rc
OUTER APPLY (SELECT STRING_AGG(CAST(c.name AS NVARCHAR(MAX)), N', ')
                        WITHIN GROUP (ORDER BY ic.key_ordinal) AS pk_cols
             FROM sys.indexes i
             JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
             JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
             WHERE i.object_id = t.object_id AND i.is_primary_key = 1) pk
WHERE t.is_ms_shipped = 0;
GO

PRINT N'3 个结构总览视图已创建';
GO

/* ============================================================
   用法示例（可直接取消注释执行）
   ------------------------------------------------------------
   -- 1) 看某张表的全部字段
   SELECT 字段序号, 字段名, 数据类型, 长度精度, 可空, 主键, 外键, 唯一, 默认值, 字段级检查约束
   FROM dbo.vw_schema_columns WHERE 表名 = N'service_case' ORDER BY 字段序号;

   -- 2) 看表规模，顺便核对示例数据是否装载完整
   SELECT 表名, 表说明, 字段数, 行数, 主键字段, 外键数, 检查约束数, 普通索引数, 唯一索引数
   FROM dbo.vw_schema_tables ORDER BY 行数 DESC, 表名;

   -- 3) 看全部外键（画 E-R 图、写报告“参照完整性”一节直接用）
   SELECT 表名, 约束名, 涉及字段, 引用表, 引用字段
   FROM dbo.vw_schema_constraints WHERE 约束类型 = N'外键' ORDER BY 表名, 约束名;

   -- 4) 看某张表的全部检查约束（枚举取值一目了然）
   SELECT 约束名, 涉及字段, 说明 AS 规则
   FROM dbo.vw_schema_constraints
   WHERE 约束类型 = N'检查约束' AND 表名 = N'service_case';

   -- 5) 各表字段类型分布（检查金额/时间/文本是否统一）
   SELECT 数据类型, COUNT(*) AS 字段数
   FROM dbo.vw_schema_columns GROUP BY 数据类型 ORDER BY 字段数 DESC;

   -- 6) 两处“部分唯一”的过滤谓词（报告里要解释的条件）
   SELECT 表名, 约束名, 涉及字段, 说明 AS 过滤条件
   FROM dbo.vw_schema_constraints WHERE 约束类型 = N'过滤唯一索引';
   ============================================================ */