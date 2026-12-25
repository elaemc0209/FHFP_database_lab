/* ============================================================
   殡仪馆全流程管理系统 —— 查询与事务演示（P8）
   目标：SQL Server 2019+（本脚本按 2022 语法编写）
   依赖：00_create_database.sql -> 01_tables.sql -> 03_seed.sql -> 04_objects.sql
   执行：
     sqlcmd -S localhost\SQL2022DEV -E -b -d FHFP_DB -f 65001 -I -i db\05_queries.sql

   内容：
     一、典型查询集（12 条：视图、连接、聚合、子查询、CTE、窗口函数、存储过程）
     二、事务演示（独立演示数据 P8-DEMO-*：提交、回滚、保存点、并发）
     三、双会话并发验证说明（两个窗口，可选）
   说明：
     - 查询集为只读；事务段使用独立演示数据 P8-DEMO-*，不改写
       BILL-2026-1102 / K-2026-1102 等已有业务数据。
     - 2.0 建立演示数据，2.1—2.5 做事务和并发演示，2.6 清理演示数据。
       若在 2.1 提交后立即停止，只会留下 P8-DEMO-* 演示数据。
     - 重复执行时 2.0 会先清理旧演示数据再重建；双会话测试前只执行 2.0 段。
   ============================================================ */

USE FHFP_DB;
GO

SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
GO

/* ============================================================
   一、典型查询集
   ============================================================ */
PRINT N'========== 一、典型查询集 ==========';

/* Q1 案件全景：直接复用 P7 的视图，查看每个案件走到哪一步、合同与账单情况 */
PRINT N'Q1 案件全景';
SELECT
    case_no             AS 案件号,
    deceased_name       AS 逝者,
    case_status         AS 案件状态,
    contract_version    AS 合同版本,
    contract_amount     AS 合同金额,
    receivable_sum      AS 应收合计,
    received_sum        AS 已收合计,
    balance             AS 欠款,
    custody_locker      AS 当前柜位,
    ash_no              AS 骨灰号,
    ash_status          AS 骨灰状态
FROM dbo.vw_case_overview
ORDER BY case_no;
GO

/* Q2 当前在馆：只取未出藏的保管记录，验证换柜后仍能准确定位当前柜位 */
PRINT N'Q2 当前在馆遗体';
SELECT
    case_no          AS 案件号,
    deceased_name    AS 逝者,
    locker_code      AS 当前柜位,
    locker_location  AS 柜位位置,
    in_time          AS 入柜时间,
    keeper_name      AS 保管人,
    hours_in_hall    AS 在馆小时数
FROM dbo.vw_custody_current
ORDER BY in_time;
GO

/* Q3 欠费账单：已作废/已退款不计入应收，按欠款从高到低列出待结算、部分支付 */
PRINT N'Q3 欠费账单';
SELECT
    bill_no       AS 账单号,
    case_no       AS 案件号,
    deceased_name AS 逝者,
    receivable    AS 应收,
    received      AS 已收,
    balance       AS 欠款,
    bill_status   AS 账单状态
FROM dbo.vw_bill_balance
WHERE bill_status IN (N'待结算', N'部分支付')
ORDER BY balance DESC, bill_no;
GO

/* Q4 捐献闸门：看哪些案件已释放、哪些禁止火化；与火化过程校验形成对照 */
PRINT N'Q4 捐献闸门';
SELECT
    case_no          AS 案件号,
    deceased_name    AS 逝者,
    donation_type    AS 捐献类型,
    dn_status        AS 协调状态,
    release_cert_no  AS 释放证明号,
    cremation_gate   AS 火化闸门
FROM dbo.vw_donation_gate
ORDER BY case_no;
GO

/* Q5 资源占用汇总：把车辆、冷藏柜、格位、火化机统一按资源类型/占用类型聚合 */
PRINT N'Q5 资源占用汇总';
SELECT
    resource_type    AS 资源类型,
    occupancy_type   AS 占用类型,
    COUNT_BIG(*)     AS 区间数,
    MIN(start_time)  AS 最早开始,
    MAX(ISNULL(end_time, CONVERT(DATETIME2(3), '9999-12-31'))) AS 最晚结束
FROM dbo.vw_resource_occupancy
GROUP BY resource_type, occupancy_type
ORDER BY resource_type, occupancy_type;
GO

/* Q6 合同版本对比：用窗口函数 LAG 找改版增量，验证 S4 从 2320 改到 3520 */
PRINT N'Q6 合同版本对比';
WITH contract_version AS (
    SELECT
        sc.case_no,
        c.version_no,
        c.contract_amount,
        LAG(c.contract_amount) OVER (
            PARTITION BY c.case_id ORDER BY c.version_no
        ) AS previous_amount
    FROM dbo.contract c
    JOIN dbo.service_case sc ON sc.case_id = c.case_id
)
SELECT
    case_no          AS 案件号,
    version_no       AS 新版本,
    previous_amount  AS 上一版金额,
    contract_amount  AS 本版金额,
    contract_amount - previous_amount AS 改版增量
FROM contract_version
WHERE previous_amount IS NOT NULL
ORDER BY case_no, version_no;
GO

/* Q7 收费结构：以每案最新合同为准，按基础/非基础汇总金额并计算占比 */
PRINT N'Q7 收费结构（最新合同）';
WITH latest_contract AS (
    SELECT
        c.case_id,
        c.contract_id,
        ROW_NUMBER() OVER (
            PARTITION BY c.case_id ORDER BY c.version_no DESC
        ) AS rn
    FROM dbo.contract c
),
itemized AS (
    SELECT
        si.category,
        lc.case_id,
        ci.quantity * ci.unit_price_snapshot AS amount
    FROM latest_contract lc
    JOIN dbo.contract_item ci ON ci.contract_id = lc.contract_id
    JOIN dbo.service_item  si ON si.item_id     = ci.item_id
    WHERE lc.rn = 1
),
category_sum AS (
    SELECT
        category,
        COUNT(DISTINCT case_id) AS case_count,
        SUM(amount)             AS amount
    FROM itemized
    GROUP BY category
)
SELECT
    category    AS 收费类别,
    case_count  AS 案件数,
    amount      AS 金额,
    CAST(amount * 100.0 / NULLIF((SELECT SUM(amount) FROM category_sum), 0) AS DECIMAL(5, 2)) AS 占比百分比
FROM category_sum
ORDER BY amount DESC;
GO

/* Q8 投诉时效：左连接案件，DATEDIFF 计算处理时长，突出 12345 舆情件的 24 小时办结 */
PRINT N'Q8 投诉与舆情处理时效';
SELECT
    c.complaint_id AS 投诉编号,
    ISNULL(sc.case_no, N'—') AS 案件号,
    c.channel     AS 渠道,
    c.category    AS 类别,
    c.is_public_opinion AS 是否舆情,
    c.created_at  AS 受理时间,
    c.closed_at   AS 办结时间,
    DATEDIFF(HOUR, c.created_at, c.closed_at) AS 处理小时,
    CASE
        WHEN c.closed_at IS NULL THEN N'未办结'
        WHEN DATEDIFF(HOUR, c.created_at, c.closed_at) <= 24 THEN N'24小时内办结'
        ELSE N'超过24小时'
    END AS 时效结论
FROM dbo.complaint c
LEFT JOIN dbo.service_case sc ON sc.case_id = c.case_id
ORDER BY c.created_at;
GO

/* Q9 案件时间线：调用 P7 的查询型存储过程，按时间串起受理/接运/入柜/出藏/火化/开单 */
PRINT N'Q9 案件时间线（S1 完整主干）';
EXEC dbo.usp_case_timeline @case_no = N'K-2026-1101';
GO

/* Q10 资源排期自检：用 LAG 检查同一资源的相邻占用区间是否重叠，预期为 0 条 */
PRINT N'Q10 资源区间重叠检查（预期 0）';
WITH occupancy AS (
    SELECT
        resource_code,
        occupancy_type,
        ref_no,
        start_time,
        ISNULL(end_time, CONVERT(DATETIME2(3), '9999-12-31')) AS end_time,
        LAG(ISNULL(end_time, CONVERT(DATETIME2(3), '9999-12-31'))) OVER (
            PARTITION BY resource_code ORDER BY start_time, ref_no
        ) AS previous_end,
        LAG(ref_no) OVER (
            PARTITION BY resource_code ORDER BY start_time, ref_no
        ) AS previous_ref
    FROM dbo.vw_resource_occupancy
    WHERE start_time IS NOT NULL
)
SELECT
    resource_code  AS 资源编号,
    occupancy_type AS 当前占用类型,
    ref_no         AS 当前占用对象,
    start_time     AS 当前开始,
    previous_ref   AS 上一占用对象,
    previous_end   AS 上一结束
FROM occupancy
WHERE previous_end IS NOT NULL
  AND start_time < previous_end
ORDER BY resource_code, start_time;
GO

/* Q11 月度业务量/收支：CTE 汇总案件数与账单应收/实收，再做 FULL JOIN 对齐月份 */
PRINT N'Q11 月度业务量与收支';
WITH case_month AS (
    SELECT
        DATEFROMPARTS(YEAR(accept_time), MONTH(accept_time), 1) AS month_start,
        COUNT(*) AS case_count
    FROM dbo.service_case
    GROUP BY DATEFROMPARTS(YEAR(accept_time), MONTH(accept_time), 1)
),
bill_month AS (
    SELECT
        DATEFROMPARTS(YEAR(created_at), MONTH(created_at), 1) AS month_start,
        SUM(CASE WHEN bill_status NOT IN (N'已作废', N'已退款') THEN receivable ELSE 0 END) AS receivable_sum,
        SUM(CASE WHEN bill_status NOT IN (N'已作废', N'已退款') THEN received   ELSE 0 END) AS received_sum
    FROM dbo.charge_bill
    GROUP BY DATEFROMPARTS(YEAR(created_at), MONTH(created_at), 1)
)
SELECT
    COALESCE(cm.month_start, bm.month_start) AS 月份,
    ISNULL(cm.case_count, 0)                 AS 案件数,
    ISNULL(bm.receivable_sum, 0)             AS 应收,
    ISNULL(bm.received_sum, 0)               AS 实收
FROM case_month cm
FULL OUTER JOIN bill_month bm ON bm.month_start = cm.month_start
ORDER BY 月份;
GO

/* Q12 二次业务：同一逝者出现多案的案件号，验证归档后再立案（S9 王秀兰） */
PRINT N'Q12 同一逝者的多案记录';
SELECT
    d.deceased_name AS 逝者,
    COUNT(*)        AS 案件数,
    STRING_AGG(sc.case_no, N'、') WITHIN GROUP (ORDER BY sc.accept_time) AS 案件号
FROM dbo.deceased d
JOIN dbo.service_case sc ON sc.deceased_id = d.deceased_id
GROUP BY d.deceased_id, d.deceased_name
HAVING COUNT(*) > 1
ORDER BY 案件数 DESC, 逝者;
GO

/* ============================================================
   二、事务演示
   ============================================================ */
PRINT N'========== 二、事务演示（独立演示数据） ==========';

/* 2.0 建立独立演示数据：不读写 BILL-2026-1102 / K-2026-1102 等业务记录 */
PRINT N'2.0 准备独立演示数据（P8-DEMO-*）';
BEGIN TRANSACTION;

DELETE FROM dbo.charge_bill
 WHERE bill_no IN (N'P8-DEMO-BILL-1', N'P8-DEMO-BILL-2');
DELETE FROM dbo.service_case
 WHERE case_no IN (N'P8-DEMO-CASE-1', N'P8-DEMO-CASE-2');
DELETE FROM dbo.deceased
 WHERE id_card_no IN (N'P8-DEMO-ID-1', N'P8-DEMO-ID-2');
DELETE FROM dbo.client
 WHERE client_name = N'P8演示承办人';

INSERT INTO dbo.client (client_name, id_card_no, phone, relation)
VALUES (N'P8演示承办人', N'P8-DEMO-CLIENT', N'00000000000', N'其他');

DECLARE @p8_client_id BIGINT =
    (SELECT client_id FROM dbo.client WHERE client_name = N'P8演示承办人');

INSERT INTO dbo.deceased (deceased_name, id_card_no, gender, death_time, death_place)
VALUES
    (N'P8演示逝者1', N'P8-DEMO-ID-1', N'未知', NULL, N'P8演示数据'),
    (N'P8演示逝者2', N'P8-DEMO-ID-2', N'未知', NULL, N'P8演示数据');

DECLARE @p8_deceased1 BIGINT =
    (SELECT deceased_id FROM dbo.deceased WHERE id_card_no = N'P8-DEMO-ID-1');
DECLARE @p8_deceased2 BIGINT =
    (SELECT deceased_id FROM dbo.deceased WHERE id_card_no = N'P8-DEMO-ID-2');

INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status, accept_time)
VALUES
    (N'P8-DEMO-CASE-1', @p8_deceased1, @p8_client_id, N'待结算', SYSDATETIME()),
    (N'P8-DEMO-CASE-2', @p8_deceased2, @p8_client_id, N'待结算', SYSDATETIME());

DECLARE @p8_case1 BIGINT =
    (SELECT case_id FROM dbo.service_case WHERE case_no = N'P8-DEMO-CASE-1');
DECLARE @p8_case2 BIGINT =
    (SELECT case_id FROM dbo.service_case WHERE case_no = N'P8-DEMO-CASE-2');

INSERT INTO dbo.charge_bill (bill_no, case_id, receivable, received, bill_status, created_at)
VALUES
    (N'P8-DEMO-BILL-1', @p8_case1, 1000.00, 0.00, N'待结算', SYSDATETIME()),
    (N'P8-DEMO-BILL-2', @p8_case2, 1000.00, 0.00, N'待结算', SYSDATETIME());

COMMIT TRANSACTION;

SELECT N'演示数据已建立' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no IN (N'P8-DEMO-BILL-1', N'P8-DEMO-BILL-2')
ORDER BY b.bill_no;
GO

/* 2.1 事务提交：只提交 P8-DEMO-BILL-1 / P8-DEMO-CASE-1 的演示数据 */
PRINT N'2.1 事务提交（P8-DEMO-BILL-1）';
BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = receivable
 WHERE bill_no = N'P8-DEMO-BILL-1';

UPDATE dbo.service_case
   SET case_status = N'已结算'
 WHERE case_no = N'P8-DEMO-CASE-1';

SELECT N'事务内（COMMIT 前）' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = N'P8-DEMO-BILL-1';

COMMIT TRANSACTION;

SELECT N'提交后（COMMIT 后可见）' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = N'P8-DEMO-BILL-1';
GO

/* 2.2 事务回滚：只修改 P8-DEMO-BILL-2 / P8-DEMO-CASE-2 */
PRINT N'2.2 事务回滚（P8-DEMO-BILL-2）';
BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = receivable
 WHERE bill_no = N'P8-DEMO-BILL-2';

UPDATE dbo.service_case
   SET case_status = N'已结算'
 WHERE case_no = N'P8-DEMO-CASE-2';

SELECT N'回滚前' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = N'P8-DEMO-BILL-2';

ROLLBACK TRANSACTION;

SELECT N'回滚后' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = N'P8-DEMO-BILL-2';
GO

/* 2.3 保存点：只修改 P8-DEMO-BILL-2 / P8-DEMO-CASE-2 */
PRINT N'2.3 保存点与部分回滚（P8-DEMO-BILL-2）';
BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = CASE WHEN received + 100 <= receivable THEN received + 100 ELSE received END
 WHERE bill_no = N'P8-DEMO-BILL-2';

SAVE TRANSACTION p8_savepoint;

UPDATE dbo.service_case
   SET case_status = N'已结算'
 WHERE case_no = N'P8-DEMO-CASE-2';

SELECT N'回滚到保存点前' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = N'P8-DEMO-BILL-2';

ROLLBACK TRANSACTION p8_savepoint;

SELECT N'回滚到保存点后' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = N'P8-DEMO-BILL-2';

ROLLBACK TRANSACTION;
GO

/* 2.4 单会话模拟：乐观并发条件更新，旧值不匹配时应影响 0 行 */
PRINT N'2.4 单会话模拟：乐观并发（P8-DEMO-BILL-2）';
DECLARE @expected_received DECIMAL(14, 2);

SELECT @expected_received = received
FROM dbo.charge_bill
WHERE bill_no = N'P8-DEMO-BILL-2';

BEGIN TRANSACTION;

/* 模拟另一个会话在本会话读完之后先收了 100 */
UPDATE dbo.charge_bill
   SET received = received + 100
 WHERE bill_no = N'P8-DEMO-BILL-2';

/* 本会话仍按先前读到的旧值做条件更新，应影响 0 行 */
UPDATE dbo.charge_bill
   SET received = received + 900
 WHERE bill_no = N'P8-DEMO-BILL-2'
   AND received = @expected_received;

SELECT @@ROWCOUNT AS 条件更新影响行数;

ROLLBACK TRANSACTION;
GO

/* 2.5 单会话持锁模拟：事务内占住 P8-DEMO-BILL-2，等待 3 秒后释放 */
PRINT N'2.5 单会话持锁模拟（P8-DEMO-BILL-2）';
BEGIN TRANSACTION;

SELECT bill_no, received, bill_status
FROM dbo.charge_bill WITH (UPDLOCK, HOLDLOCK)
WHERE bill_no = N'P8-DEMO-BILL-2';

WAITFOR DELAY '00:00:03';

ROLLBACK TRANSACTION;
GO

/* 2.6 清理演示数据：完整执行后不留下 P8-DEMO-* 记录 */
PRINT N'2.6 清理独立演示数据';
BEGIN TRANSACTION;

DELETE FROM dbo.charge_bill
 WHERE bill_no IN (N'P8-DEMO-BILL-1', N'P8-DEMO-BILL-2');
DELETE FROM dbo.service_case
 WHERE case_no IN (N'P8-DEMO-CASE-1', N'P8-DEMO-CASE-2');
DELETE FROM dbo.deceased
 WHERE id_card_no IN (N'P8-DEMO-ID-1', N'P8-DEMO-ID-2');
DELETE FROM dbo.client
 WHERE client_name = N'P8演示承办人';

COMMIT TRANSACTION;

SELECT N'演示数据已清理' AS 阶段,
       (SELECT COUNT(*) FROM dbo.charge_bill WHERE bill_no LIKE N'P8-DEMO-%') AS 遗留演示账单,
       (SELECT COUNT(*) FROM dbo.service_case WHERE case_no LIKE N'P8-DEMO-%') AS 遗留演示案件;
GO

/* 2.7 核对已有业务数据：演示前后不应被改写 */
PRINT N'2.7 现有业务数据核对';
SELECT N'业务数据基线' AS 检查,
       (SELECT received FROM dbo.charge_bill WHERE bill_no = N'BILL-2026-1102') AS 业务账单已收,
       (SELECT bill_status FROM dbo.charge_bill WHERE bill_no = N'BILL-2026-1102') AS 业务账单状态,
       (SELECT case_status FROM dbo.service_case WHERE case_no = N'K-2026-1102') AS 业务案件状态;
GO

/* ============================================================
   三、双会话并发验证说明（可选，人工执行）
   ------------------------------------------------------------
   前置：先只执行本脚本的 2.0 段，建立 P8-DEMO-BILL-2；不要执行 2.6。
   以下命令在两个 SSMS 窗口中按顺序执行。

   3.1 乐观并发（旧值条件更新影响 0 行）
   窗口 A（先执行）：
     DECLARE @old DECIMAL(14,2);
     BEGIN TRANSACTION;
     SELECT @old = received
     FROM dbo.charge_bill
     WHERE bill_no = N'P8-DEMO-BILL-2';
     WAITFOR DELAY '00:00:10';

     UPDATE dbo.charge_bill
        SET received = received + 900
      WHERE bill_no = N'P8-DEMO-BILL-2'
        AND received = @old;
     SELECT @@ROWCOUNT AS A条件更新影响行数;
     ROLLBACK TRANSACTION;

   窗口 B（在 A 等待的 10 秒内执行）：
     BEGIN TRANSACTION;
     UPDATE dbo.charge_bill
        SET received = received + 100
      WHERE bill_no = N'P8-DEMO-BILL-2';
     COMMIT TRANSACTION;

   预期：B 先提交后，A 的条件更新影响行数为 0；A 回滚后
   P8-DEMO-BILL-2 的 received 为 100、状态为“部分支付”。

   3.2 悲观锁（第二个会话等待）
   窗口 A（先执行，持锁 10 秒）：
     BEGIN TRANSACTION;
     SELECT bill_no, received, bill_status
     FROM dbo.charge_bill WITH (UPDLOCK, HOLDLOCK)
     WHERE bill_no = N'P8-DEMO-BILL-2';
     WAITFOR DELAY '00:00:10';
     ROLLBACK TRANSACTION;

   窗口 B（在 A 持锁期间执行）：
     BEGIN TRANSACTION;
     UPDATE dbo.charge_bill
        SET received = received + 100
      WHERE bill_no = N'P8-DEMO-BILL-2';
     SELECT received, bill_status
     FROM dbo.charge_bill
     WHERE bill_no = N'P8-DEMO-BILL-2';
     ROLLBACK TRANSACTION;

   预期：B 的 UPDATE 一直等待 A 的锁；A 执行 ROLLBACK 后 B 才继续，
   并读到 B 自己事务内的 received=100、状态“部分支付”。
   测试结束请执行 2.6 段清理 P8-DEMO-* 数据。

   实测记录（Windows + SQL Server 2025 Express 17.0.1000.7，
   独立测试库 FHFP_DB_P8，两个 sqlcmd 会话实测）：
   - 3.1 乐观并发：A 读旧值 received=0，B 提交 received=100/部分支付；
     A 条件更新影响行数=0；最终 received=100、部分支付。
   - 3.2 悲观锁：A 持锁 10 秒；B 等待 8418 ms 后继续，B 事务内
     received=100、部分支付；A 回滚后演示数据保持初始状态。
   ============================================================ */
PRINT N'P8 查询与事务演示脚本执行完成';
GO
