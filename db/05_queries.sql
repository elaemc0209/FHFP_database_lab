/* ============================================================
   殡仪馆全流程管理系统 —— 查询与事务演示（P8）
   目标：SQL Server 2019+（本脚本按 2022 语法编写）
   依赖：00_create_database.sql -> 01_tables.sql -> 03_seed.sql -> 04_objects.sql
   执行：
     sqlcmd -S localhost\SQL2022DEV -E -b -d FHFP_DB -f 65001 -I -i db\05_queries.sql

   内容：
     一、典型查询集（12 条：视图、连接、聚合、子查询、CTE、窗口函数、存储过程）
     二、事务演示（提交、回滚、保存点与并发）
     三、双会话并发验证说明（可选，配合两个 sqlcmd 窗口）
   说明：
     - 脚本以只读查询为主；事务段所有演示最终都恢复到执行前基线，可重复执行。
     - 事务段只依赖 03_seed.sql 的示例数据（BILL-2026-1102 / K-2026-1102）。
       若库中没有这两条基线数据，会抛出 53001，避免误改其他数据。
     - 双会话并发验证需要人工开两个窗口；脚本内给出可直接复制的命令。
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
PRINT N'========== 二、事务演示 ==========';

/* 2.1 事务提交：补收 BILL-2026-1102 尾款 960，账单转“已结清”、案件转“已结算”
   该段演示 COMMIT 后数据可见；为保持脚本可重复执行，随后在同一脚本中恢复基线。 */
PRINT N'2.1 事务提交（补收尾款）';
DECLARE @bill_no NVARCHAR(40) = N'BILL-2026-1102';
DECLARE @case_no NVARCHAR(40) = N'K-2026-1102';

IF NOT EXISTS (SELECT 1 FROM dbo.charge_bill WHERE bill_no = @bill_no)
    OR NOT EXISTS (SELECT 1 FROM dbo.service_case WHERE case_no = @case_no)
BEGIN
    THROW 53001, N'缺少 BILL-2026-1102 或 K-2026-1102，请先执行 03_seed.sql', 1;
END

DECLARE @old_received DECIMAL(14, 2), @old_case_status NVARCHAR(12);
SELECT @old_received = received
FROM dbo.charge_bill
WHERE bill_no = @bill_no;

SELECT @old_case_status = case_status
FROM dbo.service_case
WHERE case_no = @case_no;

BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = receivable
 WHERE bill_no = @bill_no;

UPDATE dbo.service_case
   SET case_status = N'已结算'
 WHERE case_no = @case_no;

SELECT N'事务内（COMMIT 前）' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;

COMMIT TRANSACTION;

SELECT N'提交后（COMMIT 后可见）' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;

/* 恢复基线，保证 05_queries.sql 可重复执行；触发器会按金额自动把账单状态归位 */
BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = @old_received
 WHERE bill_no = @bill_no;

UPDATE dbo.service_case
   SET case_status = @old_case_status
 WHERE case_no = @case_no;

COMMIT TRANSACTION;

SELECT N'已恢复基线' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;
GO

/* 2.2 事务回滚：事务内把账单改成已结清、案件改成已结算，ROLLBACK 后全部消失 */
PRINT N'2.2 事务回滚（补收后撤销）';
DECLARE @bill_no NVARCHAR(40) = N'BILL-2026-1102';
DECLARE @case_no NVARCHAR(40) = N'K-2026-1102';

IF NOT EXISTS (SELECT 1 FROM dbo.charge_bill WHERE bill_no = @bill_no)
    OR NOT EXISTS (SELECT 1 FROM dbo.service_case WHERE case_no = @case_no)
BEGIN
    THROW 53001, N'缺少 BILL-2026-1102 或 K-2026-1102，请先执行 03_seed.sql', 1;
END

BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = receivable
 WHERE bill_no = @bill_no;

UPDATE dbo.service_case
   SET case_status = N'已结算'
 WHERE case_no = @case_no;

SELECT N'回滚前' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;

ROLLBACK TRANSACTION;

SELECT N'回滚后' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;
GO

/* 2.3 保存点：先收 100，设保存点后再改案件状态，回滚到保存点只撤销后者 */
PRINT N'2.3 保存点与部分回滚';
DECLARE @bill_no NVARCHAR(40) = N'BILL-2026-1102';
DECLARE @case_no NVARCHAR(40) = N'K-2026-1102';

BEGIN TRANSACTION;

UPDATE dbo.charge_bill
   SET received = CASE WHEN received + 100 <= receivable THEN received + 100 ELSE received END
 WHERE bill_no = @bill_no;

SAVE TRANSACTION p8_savepoint;

UPDATE dbo.service_case
   SET case_status = N'已结算'
 WHERE case_no = @case_no;

SELECT N'回滚到保存点前' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;

ROLLBACK TRANSACTION p8_savepoint;

SELECT N'回滚到保存点后' AS 阶段, b.bill_no, b.received, b.bill_status, sc.case_status
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id = b.case_id
WHERE b.bill_no = @bill_no;

ROLLBACK TRANSACTION;
GO

/* 2.4 乐观并发：读旧值 -> 模拟另一会话先改 -> 条件更新影响 0 行，避免覆盖别人的收款 */
PRINT N'2.4 乐观并发（条件更新检测冲突）';
DECLARE @bill_no NVARCHAR(40) = N'BILL-2026-1102';
DECLARE @expected_received DECIMAL(14, 2);

SELECT @expected_received = received
FROM dbo.charge_bill
WHERE bill_no = @bill_no;

BEGIN TRANSACTION;

/* 模拟另一个会话在本会话读完之后先收了 100 */
UPDATE dbo.charge_bill
   SET received = received + 100
 WHERE bill_no = @bill_no;

/* 本会话仍按先前读到的旧值做条件更新，应影响 0 行 */
UPDATE dbo.charge_bill
   SET received = received + 900
 WHERE bill_no = @bill_no
   AND received = @expected_received;

SELECT @@ROWCOUNT AS 条件更新影响行数;

ROLLBACK TRANSACTION;
GO

/* 2.5 悲观锁：事务内用 UPDLOCK + HOLDLOCK 占住目标账单行，观察锁等待 */
PRINT N'2.5 悲观锁（UPDLOCK + HOLDLOCK）';
BEGIN TRANSACTION;

SELECT bill_no, received, bill_status
FROM dbo.charge_bill WITH (UPDLOCK, HOLDLOCK)
WHERE bill_no = N'BILL-2026-1102';

/* 给另一会话留出尝试更新的时间窗口；单会话执行时只是等待 3 秒 */
WAITFOR DELAY '00:00:03';

ROLLBACK TRANSACTION;
GO

/* ============================================================
   三、双会话并发验证说明（可选，人工执行）
   ------------------------------------------------------------
   下面命令不在本脚本内自动执行，用于答辩时演示“锁等待/丢失更新”。

   会话 A（先执行，持有排他锁并等待 10 秒）：
     USE FHFP_DB;
     BEGIN TRANSACTION;
     SELECT bill_no, received, bill_status
     FROM dbo.charge_bill WITH (UPDLOCK, HOLDLOCK)
     WHERE bill_no = N'BILL-2026-1102';
     WAITFOR DELAY '00:00:10';
     ROLLBACK TRANSACTION;

   会话 B（在 A 等待期间执行，会阻塞，直到 A 提交或回滚）：
     USE FHFP_DB;
     BEGIN TRANSACTION;
     UPDATE dbo.charge_bill
        SET received = received + 100
      WHERE bill_no = N'BILL-2026-1102';
     SELECT received, bill_status FROM dbo.charge_bill WHERE bill_no = N'BILL-2026-1102';
     ROLLBACK TRANSACTION;

   预期：B 在 A 释放锁前一直等待；A 回滚后 B 才能继续。若把 A 改为 COMMIT，
   B 会看到 A 提交后的值，说明 UPDLOCK/HOLDLOCK 阻止了并发写覆盖。
   ============================================================ */
PRINT N'P8 查询与事务演示脚本执行完成';
GO
