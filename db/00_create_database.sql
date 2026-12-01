/* ============================================================
   殡仪馆全流程管理系统 —— 建库脚本
   目标：SQL Server 2019
   说明：库名 FHFP_DB，排序规则 Chinese_PRC_CI_AS 以支持中文
   执行：sqlcmd -S localhost -E -b -f 65001 -i 00_create_database.sql
   ============================================================ */

IF DB_ID(N'FHFP_DB') IS NOT NULL
BEGIN
    ALTER DATABASE FHFP_DB SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE FHFP_DB;
END
GO

CREATE DATABASE FHFP_DB
    COLLATE Chinese_PRC_CI_AS;
GO

ALTER DATABASE FHFP_DB SET RECOVERY SIMPLE;
GO

USE FHFP_DB;
GO

PRINT N'FHFP_DB 创建完成';
GO
