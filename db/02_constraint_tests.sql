/* ============================================================
   约束行为验证脚本
   目的：证明“部分唯一索引 / CHECK / FK”真的能拦住脏数据
   方式：全程在一个事务内，结束回滚，不留测试数据
   执行：sqlcmd -S localhost -E -d FHFP_DB -b -I -f 65001 -i 02_constraint_tests.sql
   ============================================================ */

USE FHFP_DB;
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

BEGIN TRAN;

/* ---------- 准备最小基础数据 ---------- */
INSERT INTO dbo.employee (employee_name, post) VALUES (N'张师傅', N'火化');
DECLARE @emp BIGINT = SCOPE_IDENTITY();

INSERT INTO dbo.resource_asset (resource_code, resource_type, location) VALUES (N'CC-01', N'冷藏柜', N'一号冷藏间');
DECLARE @cold BIGINT = SCOPE_IDENTITY();
INSERT INTO dbo.resource_asset (resource_code, resource_type, location) VALUES (N'FH-01', N'火化机', N'火化车间');
DECLARE @furnace BIGINT = SCOPE_IDENTITY();
INSERT INTO dbo.resource_asset (resource_code, resource_type, location) VALUES (N'VH-01', N'车辆', N'车库');
DECLARE @vehicle BIGINT = SCOPE_IDENTITY();

INSERT INTO dbo.service_item (item_code, item_name, category, unit_price) VALUES (N'JC-01', N'遗体接运', N'基础', 300.00);
DECLARE @item BIGINT = SCOPE_IDENTITY();

INSERT INTO dbo.client (client_name, id_card_no, phone, relation) VALUES (N'李明', N'110101199001011234', N'13800000000', N'子女');
DECLARE @cli BIGINT = SCOPE_IDENTITY();

INSERT INTO dbo.deceased (deceased_name, id_card_no, gender, death_time, death_place)
VALUES (N'李老汉', N'110101195001011234', N'男', '2026-11-20 08:30:00', N'市第一医院');
DECLARE @dec BIGINT = SCOPE_IDENTITY();

/* ---------- T1 同一逝者不得有两个未终结案件 ---------- */
INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
VALUES (N'CASE-T1-A', @dec, @cli, N'受理');

BEGIN TRY
    INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
    VALUES (N'CASE-T1-B', @dec, @cli, N'受理');
    PRINT 'FAIL T1：同一逝者的第二个未终结案件竟然插入成功';
END TRY
BEGIN CATCH
    PRINT 'PASS T1 并行案件唯一：' + ERROR_MESSAGE();
END CATCH

/* ---------- T2 已归档案件不占用唯一名额，可再建新案 ---------- */
UPDATE dbo.service_case SET case_status = N'已归档' WHERE case_no = N'CASE-T1-A';

BEGIN TRY
    INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
    VALUES (N'CASE-T2-A', @dec, @cli, N'受理');
    PRINT 'PASS T2 归档后允许新案：已归档案件不占用唯一名额';
END TRY
BEGIN CATCH
    PRINT 'FAIL T2：归档后仍无法新建案件 —— ' + ERROR_MESSAGE();
END CATCH

DECLARE @case BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'CASE-T2-A');

/* ---------- T3 同一逝者只能有一份有效死亡证明 ---------- */
INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date, verify_status)
VALUES (@dec, N'CERT-001', N'正常死亡', N'市第一医院', '2026-11-20', N'有效');

BEGIN TRY
    INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date, verify_status)
    VALUES (@dec, N'CERT-002', N'正常死亡', N'市第一医院', '2026-11-21', N'有效');
    PRINT 'FAIL T3：第二份“有效”死亡证明竟然插入成功';
END TRY
BEGIN CATCH
    PRINT 'PASS T3 当前有效证明唯一：' + ERROR_MESSAGE();
END CATCH

/* ---------- T4 原证注销后，补发证可以生效 ---------- */
UPDATE dbo.death_certificate SET verify_status = N'已注销' WHERE cert_no = N'CERT-001';
BEGIN TRY
    INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date, verify_status)
    VALUES (@dec, N'CERT-002', N'正常死亡', N'市第一医院', '2026-11-21', N'有效');
    PRINT 'PASS T4 补发链：原证注销后新证可生效';
END TRY
BEGIN CATCH
    PRINT 'FAIL T4：注销后仍无法补发 —— ' + ERROR_MESSAGE();
END CATCH

/* ---------- T5 一具遗体只能火化一次 ---------- */
INSERT INTO dbo.cremation_record (case_id, operator_id, furnace_id, furnace_no, cremate_time, reviewer)
VALUES (@case, @emp, @furnace, N'1', '2026-11-22 10:00:00', N'王主管');

BEGIN TRY
    INSERT INTO dbo.cremation_record (case_id, operator_id, furnace_id, furnace_no, cremate_time, reviewer)
    VALUES (@case, @emp, @furnace, N'2', '2026-11-22 14:00:00', N'王主管');
    PRINT 'FAIL T5：同一案件第二次火化竟然插入成功';
END TRY
BEGIN CATCH
    PRINT 'PASS T5 防重复火化：' + ERROR_MESSAGE();
END CATCH

/* ---------- T6 一次火化只产出一份骨灰 ---------- */
DECLARE @cre BIGINT = (SELECT cremation_id FROM dbo.cremation_record WHERE case_id = @case);
INSERT INTO dbo.ash_record (cremation_id, ash_no, weight_g, seal_no, ash_status)
VALUES (@cre, N'ASH-001', 2400.00, N'SEAL-001', N'待领取');

BEGIN TRY
    INSERT INTO dbo.ash_record (cremation_id, ash_no, weight_g, seal_no, ash_status)
    VALUES (@cre, N'ASH-002', 2400.00, N'SEAL-002', N'待领取');
    PRINT 'FAIL T6：同一火化记录产出第二份骨灰竟然成功';
END TRY
BEGIN CATCH
    PRINT 'PASS T6 骨灰唯一：' + ERROR_MESSAGE();
END CATCH

/* ---------- T7 捐献“已释放”必须有释放证明与时间 ---------- */
BEGIN TRY
    INSERT INTO dbo.donation_coordination (case_id, donation_type, witness_count, dn_status)
    VALUES (@case, N'器官', 2, N'已释放');
    PRINT 'FAIL T7：无释放证明却标记“已释放”竟然成功';
END TRY
BEGIN CATCH
    PRINT 'PASS T7 捐献释放校验：' + ERROR_MESSAGE();
END CATCH

BEGIN TRY
    INSERT INTO dbo.donation_coordination (case_id, donation_type, witness_count, release_cert_no, dn_status, released_at)
    VALUES (@case, N'器官', 2, N'REL-2026-001', N'已释放', '2026-11-21 09:00:00');
    PRINT 'PASS T7b 合法释放数据：插入成功';
END TRY
BEGIN CATCH
    PRINT 'FAIL T7b：合法数据被拒 —— ' + ERROR_MESSAGE();
END CATCH

/* ---------- T8 金额不得为负 ---------- */
BEGIN TRY
    INSERT INTO dbo.charge_bill (bill_no, case_id, receivable, received, bill_status)
    VALUES (N'BILL-T8', @case, -100.00, 0, N'待结算');
    PRINT 'FAIL T8：负数应收竟然被接受';
END TRY
BEGIN CATCH
    PRINT 'PASS T8 金额非负：' + ERROR_MESSAGE();
END CATCH

/* ---------- T9 资源类型枚举 ---------- */
BEGIN TRY
    INSERT INTO dbo.resource_asset (resource_code, resource_type, location) VALUES (N'XX-01', N'飞机', N'停机坪');
    PRINT 'FAIL T9：非法资源类型竟然被接受';
END TRY
BEGIN CATCH
    PRINT 'PASS T9 枚举校验：' + ERROR_MESSAGE();
END CATCH

/* ---------- T10 外键约束 ---------- */
BEGIN TRY
    INSERT INTO dbo.transport_run (case_id, driver_id, vehicle_id) VALUES (999999, @emp, @vehicle);
    PRINT 'FAIL T10：引用不存在的案件竟然成功';
END TRY
BEGIN CATCH
    PRINT 'PASS T10 外键约束：' + ERROR_MESSAGE();
END CATCH

/* ---------- 汇总 ---------- */
SELECT
    (SELECT COUNT(*) FROM sys.tables WHERE schema_id = SCHEMA_ID('dbo'))  AS 表数量,
    (SELECT COUNT(*) FROM sys.foreign_keys)                                AS 外键数量,
    (SELECT COUNT(*) FROM sys.check_constraints)                           AS 检查约束数量,
    (SELECT COUNT(*) FROM sys.indexes WHERE is_unique = 1 AND has_filter = 1) AS 过滤唯一索引数量;

ROLLBACK TRAN;
PRINT N'测试事务已回滚，库内未留测试数据';
GO
