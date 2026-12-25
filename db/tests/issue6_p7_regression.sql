/* ============================================================
   Issue #6（P7）回归测试：多账单结算 / 已火化案件入柜 / 并发前置校验
   用途：验证 04_objects.sql 中 usp_settle_bill、usp_store_body 等过程的修复
   执行：只能在独立测试库运行，禁止在业务库 FHFP_DB 上执行
         sqlcmd -S localhost -E -b -d FHFP_DB_TEST -f 65001 -I -i db\tests\issue6_p7_regression.sql -W
   说明：脚本自带测试夹具（K-T6-* / BILL-T6-* / CC-T6-* / VH-T6-*），开始与结束都会清理；
         任一项不符合预期立即 THROW 退出（sqlcmd -b 返回非 0），全部通过则打印 PASS 汇总。
   ============================================================ */

SET NOCOUNT ON;

IF DB_NAME() = N'FHFP_DB'
    THROW 59000, N'禁止在业务库 FHFP_DB 上执行回归测试：请先建独立测试库（如 FHFP_DB_TEST），用 sqlcmd -d FHFP_DB_TEST 执行本脚本。', 1;

DECLARE @pass INT = 0, @msg NVARCHAR(2048);

/* ============================================================
   0. 清理旧夹具（上次中断时残留），再准备本次夹具
   ============================================================ */
DELETE FROM dbo.charge_bill        WHERE bill_no LIKE N'BILL-T6-%';
DELETE FROM dbo.cremation_record   WHERE case_id IN (SELECT case_id FROM dbo.service_case WHERE case_no LIKE N'K-T6-%');
DELETE FROM dbo.custody_record     WHERE case_id IN (SELECT case_id FROM dbo.service_case WHERE case_no LIKE N'K-T6-%');
DELETE FROM dbo.transport_run      WHERE case_id IN (SELECT case_id FROM dbo.service_case WHERE case_no LIKE N'K-T6-%');
DELETE FROM dbo.service_case       WHERE case_no LIKE N'K-T6-%';
DELETE FROM dbo.death_certificate  WHERE cert_no LIKE N'CERT-T6-%';
DELETE FROM dbo.deceased           WHERE id_card_no LIKE N'T6-%';
DELETE FROM dbo.client             WHERE id_card_no = N'T6-CLIENT';
DELETE FROM dbo.resource_asset     WHERE resource_code LIKE N'%-T6-%';

INSERT INTO dbo.client (client_name, id_card_no, phone, relation)
VALUES (N'回归测试承办人', N'T6-CLIENT', N'13900000000', N'其他');
DECLARE @cli BIGINT = (SELECT client_id FROM dbo.client WHERE id_card_no = N'T6-CLIENT');

INSERT INTO dbo.resource_asset (resource_code, resource_type, location) VALUES
    (N'CC-T6-1', N'冷藏柜', N'测试柜位 1'),
    (N'CC-T6-2', N'冷藏柜', N'测试柜位 2'),
    (N'CC-T6-3', N'冷藏柜', N'测试柜位 3'),
    (N'VH-T6-1', N'车辆',   N'测试车辆 1');

/* 夹具 A：两笔账单（2000 待结算 + 800 已收 200 部分支付），案件已火化 */
INSERT INTO dbo.deceased (deceased_name, id_card_no, gender) VALUES (N'夹具甲', N'T6-001', N'男');
INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date)
    SELECT deceased_id, N'CERT-T6-001', N'正常死亡', N'测试医院', '2026-12-01' FROM dbo.deceased WHERE id_card_no = N'T6-001';
INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
    SELECT N'K-T6-SETTLE-MULTI', deceased_id, @cli, N'已火化' FROM dbo.deceased WHERE id_card_no = N'T6-001';

/* 夹具 B：一笔待结算 + 一笔已作废 + 一笔已退款，案件待结算 */
INSERT INTO dbo.deceased (deceased_name, id_card_no, gender) VALUES (N'夹具乙', N'T6-002', N'女');
INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date)
    SELECT deceased_id, N'CERT-T6-002', N'正常死亡', N'测试医院', '2026-12-01' FROM dbo.deceased WHERE id_card_no = N'T6-002';
INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
    SELECT N'K-T6-SETTLE-VOID', deceased_id, @cli, N'待结算' FROM dbo.deceased WHERE id_card_no = N'T6-002';

/* 夹具 C：正常入柜/换柜用的案件（接运中） */
INSERT INTO dbo.deceased (deceased_name, id_card_no, gender) VALUES (N'夹具丙', N'T6-003', N'男');
INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date)
    SELECT deceased_id, N'CERT-T6-003', N'正常死亡', N'测试医院', '2026-12-01' FROM dbo.deceased WHERE id_card_no = N'T6-003';
INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
    SELECT N'K-T6-CUSTODY-OK', deceased_id, @cli, N'接运中' FROM dbo.deceased WHERE id_card_no = N'T6-003';

/* 夹具 D：状态仍在白名单内（在馆保管）但已有火化记录，验证火化记录检查本身会拦截 */
INSERT INTO dbo.deceased (deceased_name, id_card_no, gender) VALUES (N'夹具丁', N'T6-004', N'男');
INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date)
    SELECT deceased_id, N'CERT-T6-004', N'正常死亡', N'测试医院', '2026-12-01' FROM dbo.deceased WHERE id_card_no = N'T6-004';
INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
    SELECT N'K-T6-CUSTODY-CREM', deceased_id, @cli, N'在馆保管' FROM dbo.deceased WHERE id_card_no = N'T6-004';
INSERT INTO dbo.cremation_record (case_id, operator_id, furnace_id, furnace_no, cremate_time, reviewer)
    SELECT sc.case_id, e.employee_id, ra.resource_id, N'99', '2026-12-01 09:00:00', N'回归测试'
    FROM dbo.service_case sc
    JOIN dbo.employee e ON e.employee_name = N'郑海'
    JOIN dbo.resource_asset ra ON ra.resource_code = N'FH-01'
    WHERE sc.case_no = N'K-T6-CUSTODY-CREM';

INSERT INTO dbo.charge_bill (bill_no, case_id, receivable, received, bill_status) VALUES
    (N'BILL-T6-SM-1', (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-MULTI'), 2000.00,    0.00, N'待结算'),
    (N'BILL-T6-SM-2', (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-MULTI'),  800.00,  200.00, N'部分支付'),
    (N'BILL-T6-SV-1', (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-VOID'),   500.00,    0.00, N'待结算'),
    (N'BILL-T6-SV-2', (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-VOID'),   300.00,    0.00, N'已作废'),
    (N'BILL-T6-SV-3', (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-VOID'),   200.00,  200.00, N'已退款');

/* ============================================================
   1. 多账单案件：第一张收齐后不得提前结算
   ============================================================ */
EXEC dbo.usp_settle_bill @bill_no = N'BILL-T6-SM-1', @amount = 2000.00;

IF (SELECT bill_status FROM dbo.charge_bill WHERE bill_no = N'BILL-T6-SM-1') <> N'已结清'
    THROW 59001, N'FAIL 1：第一张账单收齐后状态应为已结清', 1;
IF (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-MULTI') <> N'已火化'
BEGIN
    SET @msg = N'FAIL 1：第一张收齐 2000 后案件被提前改成“' + (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-MULTI') + N'”，应保持已火化/未结算';
    THROW 59001, @msg, 1;
END
SET @pass += 1;
PRINT N'PASS 1  多账单：第一张收齐 2000 后第二张仍部分支付，案件保持“已火化”未提前结算';

/* 补交 600 后两张都结清，才推进为已结算 */
EXEC dbo.usp_settle_bill @bill_no = N'BILL-T6-SM-2', @amount = 600.00;
IF (SELECT bill_status FROM dbo.charge_bill WHERE bill_no = N'BILL-T6-SM-2') <> N'已结清'
    THROW 59001, N'FAIL 2：补交 600 后第二张应为已结清', 1;
IF (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-MULTI') <> N'已结算'
    THROW 59001, N'FAIL 2：全部有效账单结清后案件应变为已结算', 1;
SET @pass += 1;
PRINT N'PASS 2  多账单：补齐第二张剩余 600 后两张均已结清，案件推进为“已结算”';

/* ============================================================
   2. 已作废 / 已退款账单不阻塞结算
   ============================================================ */
EXEC dbo.usp_settle_bill @bill_no = N'BILL-T6-SV-1', @amount = 500.00;
IF (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-T6-SETTLE-VOID') <> N'已结算'
    THROW 59001, N'FAIL 3：有效账单收齐后，已作废/已退款账单不应阻塞结算', 1;
SET @pass += 1;
PRINT N'PASS 3  账单：唯一有效账单收齐后，已作废与已退款账单不阻塞，案件推进为“已结算”';

/* ============================================================
   3. 入柜：已火化案件（示例 K-2026-1102 待结算 + 火化记录）必须拒绝
   ============================================================ */
DECLARE @cnt_before INT = (SELECT COUNT(*) FROM dbo.custody_record WHERE case_id = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1102'));
DECLARE @status_before NVARCHAR(12) = (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-2026-1102');

BEGIN TRY
    EXEC dbo.usp_store_body @case_no = N'K-2026-1102', @locker_code = N'CC-T6-1', @keeper_name = N'赵敏';
    THROW 59001, N'FAIL 4：示例案件 K-2026-1102（待结算 + 已有火化记录）竟然入柜成功', 1;
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 59001 THROW;
    IF ERROR_NUMBER() <> 52022 THROW 59001, N'FAIL 4：K-2026-1102 入柜被拒但错误号不是预期的 52022', 1;
    PRINT N'PASS 4a 拒绝入柜 [' + CAST(ERROR_NUMBER() AS NVARCHAR(10)) + N'] ' + ERROR_MESSAGE();
END CATCH

IF (SELECT COUNT(*) FROM dbo.custody_record WHERE case_id = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1102')) <> @cnt_before
    THROW 59001, N'FAIL 4b：被拒后仍新增了保管记录', 1;
IF (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-2026-1102') <> @status_before
    THROW 59001, N'FAIL 4b：被拒后案件状态发生变化', 1;
SET @pass += 1;
PRINT N'PASS 4b 被拒后未新增保管记录，案件 K-2026-1102 状态保持“待结算”';

/* 状态在允许范围内但已有火化记录：应被 52027 火化记录检查拦截 */
BEGIN TRY
    EXEC dbo.usp_store_body @case_no = N'K-T6-CUSTODY-CREM', @locker_code = N'CC-T6-1', @keeper_name = N'赵敏';
    THROW 59001, N'FAIL 5：状态为在馆保管但已有火化记录的案件竟然入柜成功', 1;
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 59001 THROW;
    IF ERROR_NUMBER() <> 52027 THROW 59001, N'FAIL 5：期望错误号 52027（已有火化记录），实际不符', 1;
    PRINT N'PASS 5  火化记录检查 [' + CAST(ERROR_NUMBER() AS NVARCHAR(10)) + N'] ' + ERROR_MESSAGE();
END CATCH
SET @pass += 1;

/* ============================================================
   4. 入柜：正常入柜 + 换柜仍应成功
   ============================================================ */
DECLARE @custody_id BIGINT;
EXEC dbo.usp_store_body @case_no = N'K-T6-CUSTODY-OK', @locker_code = N'CC-T6-1', @keeper_name = N'赵敏', @in_time = '2026-12-20 08:00:00', @custody_id = @custody_id OUTPUT;
IF (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-T6-CUSTODY-OK') <> N'在馆保管'
    THROW 59001, N'FAIL 6：正常入柜后案件状态应为在馆保管', 1;
IF (SELECT COUNT(*) FROM dbo.custody_record WHERE case_id = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-CUSTODY-OK') AND out_time IS NULL) <> 1
    THROW 59001, N'FAIL 6：正常入柜后应有且仅有一条未出藏记录', 1;
SET @pass += 1;
PRINT N'PASS 6  正常入柜：案件 K-T6-CUSTODY-OK 入柜 CC-T6-1 成功，状态推进为“在馆保管”';

EXEC dbo.usp_store_body @case_no = N'K-T6-CUSTODY-OK', @locker_code = N'CC-T6-2', @keeper_name = N'赵敏', @in_time = '2026-12-21 08:00:00', @custody_id = @custody_id OUTPUT;
IF (SELECT COUNT(*) FROM dbo.custody_record WHERE case_id = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-CUSTODY-OK') AND out_time IS NULL) <> 1
    THROW 59001, N'FAIL 7：换柜后应只有一条未出藏记录', 1;
IF (SELECT ra.resource_code FROM dbo.custody_record k JOIN dbo.resource_asset ra ON ra.resource_id = k.resource_id
    WHERE k.case_id = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-T6-CUSTODY-OK') AND k.out_time IS NULL) <> N'CC-T6-2'
    THROW 59001, N'FAIL 7：换柜后未出藏记录应指向 CC-T6-2', 1;
SET @pass += 1;
PRINT N'PASS 7  换柜：K-T6-CUSTODY-OK 由 CC-T6-1 换至 CC-T6-2 成功，旧记录已关闭，仅一条未出藏记录';

/* ============================================================
   5. 原有负向校验未被破坏（抽样）
   ============================================================ */
BEGIN TRY
    EXEC dbo.usp_settle_bill @bill_no = N'BILL-T6-SM-2', @amount = 0.01;
    THROW 59001, N'FAIL 8：已结清账单超额收款竟然成功', 1;
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 59001 THROW;
    IF ERROR_NUMBER() <> 52044 THROW 59001, N'FAIL 8：超额收款错误号不是 52044', 1;
    PRINT N'PASS 8  超额拒收 [' + CAST(ERROR_NUMBER() AS NVARCHAR(10)) + N'] ' + ERROR_MESSAGE();
END CATCH
SET @pass += 1;

/* ============================================================
   6. 清理夹具
   ============================================================ */
DELETE FROM dbo.charge_bill        WHERE bill_no LIKE N'BILL-T6-%';
DELETE FROM dbo.cremation_record   WHERE case_id IN (SELECT case_id FROM dbo.service_case WHERE case_no LIKE N'K-T6-%');
DELETE FROM dbo.custody_record     WHERE case_id IN (SELECT case_id FROM dbo.service_case WHERE case_no LIKE N'K-T6-%');
DELETE FROM dbo.transport_run      WHERE case_id IN (SELECT case_id FROM dbo.service_case WHERE case_no LIKE N'K-T6-%');
DELETE FROM dbo.service_case       WHERE case_no LIKE N'K-T6-%';
DELETE FROM dbo.death_certificate  WHERE cert_no LIKE N'CERT-T6-%';
DELETE FROM dbo.deceased           WHERE id_card_no LIKE N'T6-%';
DELETE FROM dbo.client             WHERE id_card_no = N'T6-CLIENT';
DELETE FROM dbo.resource_asset     WHERE resource_code LIKE N'%-T6-%';

PRINT N'==== 全部通过：共 ' + CAST(@pass AS NVARCHAR(10)) + N' 项 PASS，夹具已清理 ====';
GO
