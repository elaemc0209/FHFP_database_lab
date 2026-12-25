/* ============================================================
   殡仪馆全流程管理系统 —— 数据库对象脚本（P7：视图 / 触发器 / 存储过程）
   目标：SQL Server 2019+（CREATE OR ALTER 需 2016 SP1 以上；本机 2022 验证）
   执行：sqlcmd -S localhost\SQL2022DEV -E -b -d FHFP_DB -f 65001 -I -i db\04_objects.sql
   约定：
     - 全部对象用 CREATE OR ALTER 写，可重复执行，不删数据
     - 视图只读，中文列名；触发器做跨行/跨表校验，存储过程编排业务流程
     - 资源排期排他：车辆、冷藏柜、骨灰格位三类资源都按“时间区间不重叠”校验
       （区间右端为空表示“至今”，按 9999-12-31 参与比较）
     - 触发器与存储过程出错一律 ROLLBACK + THROW，sqlcmd -b 能直接捕获非 0 退出码
   ============================================================ */

USE FHFP_DB;
GO

/* 触发器里会写带过滤唯一索引的表，会话选项必须与 01_tables.sql 一致 */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
GO

/* ============================================================
   1. 视图：把多表连接固化，供应用与报表直接查
   ============================================================ */

/* 1.1 案件全景：一行看完一个案件的进展、金额与资源占用 */
CREATE OR ALTER VIEW dbo.vw_case_overview
AS
SELECT
    sc.case_id,
    sc.case_no,
    d.deceased_name,
    d.gender,
    cl.client_name                     AS lead_client_name,
    cl.phone                           AS lead_client_phone,
    sc.case_status,
    sc.accept_time,
    sc.close_time,
    ct.version_no                      AS contract_version,
    ct.contract_amount,
    ISNULL(b.receivable_sum, 0)        AS receivable_sum,
    ISNULL(b.received_sum, 0)          AS received_sum,
    ISNULL(b.receivable_sum, 0) - ISNULL(b.received_sum, 0) AS balance,
    cur.locker_code                    AS custody_locker,
    cur.in_time                        AS custody_in_time,
    cr.cremate_time,
    ar.ash_no,
    ar.ash_status,
    st.end_date                        AS storage_end_date
FROM dbo.service_case sc
JOIN dbo.deceased d   ON d.deceased_id = sc.deceased_id
JOIN dbo.client   cl  ON cl.client_id  = sc.lead_client_id
OUTER APPLY (
    SELECT TOP (1) c.version_no, c.contract_amount
    FROM dbo.contract c
    WHERE c.case_id = sc.case_id
    ORDER BY c.version_no DESC
) ct
OUTER APPLY (
    SELECT
        SUM(CASE WHEN cb.bill_status NOT IN (N'已作废', N'已退款') THEN cb.receivable ELSE 0 END) AS receivable_sum,
        SUM(CASE WHEN cb.bill_status NOT IN (N'已作废', N'已退款') THEN cb.received   ELSE 0 END) AS received_sum
    FROM dbo.charge_bill cb
    WHERE cb.case_id = sc.case_id
) b
OUTER APPLY (
    SELECT TOP (1) ra.resource_code AS locker_code, k.in_time
    FROM dbo.custody_record k
    JOIN dbo.resource_asset ra ON ra.resource_id = k.resource_id
    WHERE k.case_id = sc.case_id AND k.out_time IS NULL
    ORDER BY k.in_time DESC
) cur
LEFT JOIN dbo.cremation_record cr ON cr.case_id = sc.case_id
LEFT JOIN dbo.ash_record       ar ON ar.cremation_id = cr.cremation_id
OUTER APPLY (
    SELECT TOP (1) s.end_date
    FROM dbo.ash_storage s
    WHERE s.ash_id = ar.ash_id
    ORDER BY s.start_date DESC
) st;
GO

/* 1.2 当前在馆遗体：未出藏的保管记录才代表“此刻躺在哪个柜” */
CREATE OR ALTER VIEW dbo.vw_custody_current
AS
SELECT
    k.custody_id,
    sc.case_no,
    d.deceased_name,
    ra.resource_code                   AS locker_code,
    ra.location                        AS locker_location,
    k.in_time,
    e.employee_name                    AS keeper_name,
    DATEDIFF(HOUR, k.in_time, SYSDATETIME()) AS hours_in_hall
FROM dbo.custody_record k
JOIN dbo.service_case  sc ON sc.case_id    = k.case_id
JOIN dbo.deceased      d  ON d.deceased_id = sc.deceased_id
JOIN dbo.resource_asset ra ON ra.resource_id = k.resource_id
JOIN dbo.employee      e  ON e.employee_id = k.keeper_id
WHERE k.out_time IS NULL;
GO

/* 1.3 账单余额：已作废与已退款的单不计入应收口径 */
CREATE OR ALTER VIEW dbo.vw_bill_balance
AS
SELECT
    b.bill_id,
    b.bill_no,
    sc.case_no,
    d.deceased_name,
    b.receivable,
    b.received,
    b.receivable - b.received          AS balance,
    b.bill_status,
    b.created_at
FROM dbo.charge_bill b
JOIN dbo.service_case sc ON sc.case_id    = b.case_id
JOIN dbo.deceased     d  ON d.deceased_id = sc.deceased_id;
GO

/* 1.4 捐献闸门：明确哪类案件“不得火化” */
CREATE OR ALTER VIEW dbo.vw_donation_gate
AS
SELECT
    dn.donation_id,
    sc.case_no,
    d.deceased_name,
    dn.donation_type,
    dn.dn_status,
    dn.release_cert_no,
    dn.released_at,
    dn.receiving_org,
    CASE
        WHEN dn.dn_status = N'已释放'                        THEN N'可火化'
        WHEN dn.dn_status IN (N'已驳回', N'已终止')           THEN N'不涉及捐献'
        ELSE N'待释放-禁止火化'
    END AS cremation_gate
FROM dbo.donation_coordination dn
JOIN dbo.service_case sc ON sc.case_id    = dn.case_id
JOIN dbo.deceased     d  ON d.deceased_id = sc.deceased_id;
GO

/* 1.5 资源占用台账：车辆任务、遗体保管、骨灰寄存、火化作业统一成“区间” */
CREATE OR ALTER VIEW dbo.vw_resource_occupancy
AS
SELECT
    ra.resource_code,
    ra.resource_type,
    occ.occupancy_type,
    occ.ref_no,
    occ.start_time,
    occ.end_time
FROM dbo.resource_asset ra
JOIN (
    /* 车辆接运任务 */
    SELECT t.vehicle_id          AS resource_id,
           N'车辆接运'            AS occupancy_type,
           sc.case_no             AS ref_no,
           t.depart_time          AS start_time,
           t.arrive_time          AS end_time
    FROM dbo.transport_run t
    JOIN dbo.service_case sc ON sc.case_id = t.case_id

    UNION ALL

    /* 冷藏柜保管 */
    SELECT k.resource_id,
           N'遗体保管',
           sc.case_no,
           k.in_time,
           k.out_time
    FROM dbo.custody_record k
    JOIN dbo.service_case sc ON sc.case_id = k.case_id

    UNION ALL

    /* 骨灰格位寄存 */
    SELECT s.resource_id,
           N'骨灰寄存',
           ar.ash_no,
           CAST(s.start_date AS DATETIME2(3)),
           CAST(s.end_date   AS DATETIME2(3))
    FROM dbo.ash_storage s
    JOIN dbo.ash_record ar ON ar.ash_id = s.ash_id

    UNION ALL

    /* 火化机作业 */
    SELECT cr.furnace_id,
           N'火化作业',
           sc.case_no,
           cr.cremate_time,
           cr.cremate_time
    FROM dbo.cremation_record cr
    JOIN dbo.service_case sc ON sc.case_id = cr.case_id
) occ ON occ.resource_id = ra.resource_id;
GO

PRINT N'5 个视图创建完成';
GO

/* ============================================================
   2. 触发器：跨行/跨表校验，约束表达不了的部分放这里
   ============================================================ */

/* 2.1 车辆排期排他：同一车辆的重叠区间只能有一个任务 */
CREATE OR ALTER TRIGGER dbo.trg_transport_no_overlap
ON dbo.transport_run
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.transport_run t
          ON t.vehicle_id = i.vehicle_id
         AND t.transport_id <> i.transport_id
        WHERE i.depart_time IS NOT NULL
          AND t.depart_time IS NOT NULL
          AND ISNULL(i.arrive_time, CONVERT(DATETIME2(3), '9999-12-31')) > t.depart_time
          AND i.depart_time < ISNULL(t.arrive_time, CONVERT(DATETIME2(3), '9999-12-31'))
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51001, N'车辆排期冲突：同一车辆在同一时段只能执行一个接运任务', 1;
    END
END
GO

/* 2.2 冷藏柜排他：一个柜同一时刻只能放一具遗体；同一案件不得同时占两个柜 */
CREATE OR ALTER TRIGGER dbo.trg_custody_no_overlap
ON dbo.custody_record
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    /* 柜位区间重叠 */
    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.custody_record c
          ON c.resource_id = i.resource_id
         AND c.custody_id <> i.custody_id
        WHERE ISNULL(i.out_time, CONVERT(DATETIME2(3), '9999-12-31')) > c.in_time
          AND i.in_time < ISNULL(c.out_time, CONVERT(DATETIME2(3), '9999-12-31'))
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51002, N'柜位冲突：该冷藏柜在所选时段已有其他遗体存放', 1;
    END

    /* 同一案件两条未出藏记录 = 人还在两个柜里 */
    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.custody_record c
          ON c.case_id = i.case_id
         AND c.custody_id <> i.custody_id
        WHERE i.out_time IS NULL
          AND c.out_time IS NULL
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51003, N'保管冲突：同一案件只能有一条未出藏记录，换柜请先关闭上一条', 1;
    END
END
GO

/* 2.3 骨灰格位排他：同一格位的寄存区间不得重叠 */
CREATE OR ALTER TRIGGER dbo.trg_ash_storage_no_overlap
ON dbo.ash_storage
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.ash_storage s
          ON s.resource_id = i.resource_id
         AND s.storage_id <> i.storage_id
        WHERE ISNULL(i.end_date, CONVERT(DATE, '9999-12-31')) > s.start_date
          AND i.start_date < ISNULL(s.end_date, CONVERT(DATE, '9999-12-31'))
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51004, N'格位冲突：该骨灰格位在所选时段已被占用', 1;
    END
END
GO

/* 2.4 火化前置校验：有效死亡证明 + 已出藏 + 捐献已释放，三者缺一不可 */
CREATE OR ALTER TRIGGER dbo.trg_cremation_guard
ON dbo.cremation_record
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.service_case c ON c.case_id = i.case_id
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.death_certificate d
            WHERE d.deceased_id = c.deceased_id
              AND d.verify_status = N'有效'
        )
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51005, N'火化被拒绝：该案件逝者没有有效死亡证明', 1;
    END

    IF EXISTS (
        SELECT 1
        FROM inserted i
        WHERE EXISTS (
            SELECT 1 FROM dbo.custody_record k
            WHERE k.case_id = i.case_id AND k.out_time IS NULL
        )
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51006, N'火化被拒绝：遗体仍在柜，未办理出藏', 1;
    END

    IF EXISTS (
        SELECT 1
        FROM inserted i
        WHERE EXISTS (
            SELECT 1 FROM dbo.donation_coordination dn
            WHERE dn.case_id = i.case_id
              AND dn.dn_status IN (N'评估中', N'已同意')
        )
    )
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51007, N'火化被拒绝：器官/遗体捐献尚未取得释放证明', 1;
    END
END
GO

/* 2.5 账单金额护栏：已收不得超应收，并按金额自动归位状态（作废/退款不动） */
CREATE OR ALTER TRIGGER dbo.trg_bill_amount_guard
ON dbo.charge_bill
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (SELECT 1 FROM inserted WHERE received > receivable)
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51008, N'账单校验失败：已收金额不能大于应收金额', 1;
    END

    UPDATE b
       SET b.bill_status = CASE
               WHEN b.received = 0                       THEN N'待结算'
               WHEN b.received < b.receivable            THEN N'部分支付'
               ELSE N'已结清'
           END
    FROM dbo.charge_bill b
    JOIN inserted i ON i.bill_id = b.bill_id
    WHERE b.bill_status NOT IN (N'已作废', N'已退款')
      AND b.bill_status <> CASE
               WHEN b.received = 0                       THEN N'待结算'
               WHEN b.received < b.receivable            THEN N'部分支付'
               ELSE N'已结清'
           END;
END
GO

PRINT N'5 个触发器创建完成';
GO

/* ============================================================
   3. 存储过程：把“受理 → 接运 → 保管 → 火化 → 结算 → 归档”串起来
   ============================================================ */

/* 3.1 受理立案：建逝者主档（可复用）+ 承办人（可复用）+ 案件 */
CREATE OR ALTER PROCEDURE dbo.usp_accept_case
    @deceased_name NVARCHAR(50),
    @lead_client   NVARCHAR(50),
    @id_card_no    NVARCHAR(32)  = NULL,
    @gender        NVARCHAR(4)   = NULL,
    @death_time    DATETIME2(3)  = NULL,
    @death_place   NVARCHAR(200) = NULL,
    @client_phone  NVARCHAR(32)  = NULL,
    @relation      NVARCHAR(20)  = NULL,
    @case_no       NVARCHAR(40)  = NULL OUTPUT,
    @case_id       BIGINT        = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        IF @deceased_name IS NULL OR LTRIM(RTRIM(@deceased_name)) = N''
            THROW 52001, N'受理失败：逝者姓名不能为空', 1;
        IF @lead_client IS NULL OR LTRIM(RTRIM(@lead_client)) = N''
            THROW 52002, N'受理失败：承办人姓名不能为空', 1;

        DECLARE @deceased_id BIGINT, @client_id BIGINT, @seq INT;

        BEGIN TRANSACTION;

        /* 逝者主档：有身份证按证件号复用（支持迁葬等二次业务），否则按姓名+性别判重 */
        SELECT @deceased_id = deceased_id
        FROM dbo.deceased
        WHERE (@id_card_no IS NOT NULL AND id_card_no = @id_card_no)
           OR (@id_card_no IS NULL AND deceased_name = @deceased_name
               AND ISNULL(gender, N'') = ISNULL(@gender, N''));

        IF @deceased_id IS NULL
        BEGIN
            INSERT dbo.deceased (deceased_name, id_card_no, gender, death_time, death_place)
            VALUES (@deceased_name, @id_card_no, @gender, @death_time, @death_place);
            SET @deceased_id = SCOPE_IDENTITY();
        END

        /* 承办人按姓名 + 电话判重 */
        SELECT @client_id = client_id
        FROM dbo.client
        WHERE client_name = @lead_client
          AND ISNULL(phone, N'') = ISNULL(@client_phone, N'');

        IF @client_id IS NULL
        BEGIN
            INSERT dbo.client (client_name, phone, relation)
            VALUES (@lead_client, @client_phone, @relation);
            SET @client_id = SCOPE_IDENTITY();
        END

        /* 案件号：K-yyyyMMdd-流水号，流水号取现有最大后四位 + 1 */
        IF @case_no IS NULL
        BEGIN
            SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(case_no, 4) AS INT)), 0) + 1
            FROM dbo.service_case
            WHERE case_no LIKE N'K-%';

            SET @case_no = N'K-' + CONVERT(NVARCHAR(8), SYSDATETIME(), 112)
                         + N'-' + RIGHT(N'0000' + CONVERT(NVARCHAR(10), @seq), 4);
        END

        INSERT dbo.service_case (case_no, deceased_id, lead_client_id, case_status)
        VALUES (@case_no, @deceased_id, @client_id, N'受理');

        SET @case_id = SCOPE_IDENTITY();

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        /* 2601/2627：撞上“同一逝者并行案件唯一”过滤索引 */
        IF ERROR_NUMBER() IN (2601, 2627)
            THROW 52003, N'受理失败：该逝者已有在办案件，请先办结或改用迁葬类业务', 1;
        THROW;
    END CATCH
END
GO

/* 3.2 接运排班：司机岗位、车辆类型、车辆时段排他三重校验
   并发：事务内先锁案件行、再锁车辆资源行；同案/同车的并发排班在此排队，
   后到的事务拿到锁后读到的是先提交的结果，不会用过期状态做判断 */
CREATE OR ALTER PROCEDURE dbo.usp_schedule_transport
    @case_no       NVARCHAR(40),
    @driver_name   NVARCHAR(50),
    @vehicle_code  NVARCHAR(40),
    @depart_time   DATETIME2(3) = NULL,
    @arrive_time   DATETIME2(3) = NULL,
    @transport_id  BIGINT       = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @case_id BIGINT, @case_status NVARCHAR(12),
                @driver_id BIGINT, @vehicle_id BIGINT, @vehicle_type NVARCHAR(20);

        SET @depart_time = ISNULL(@depart_time, SYSDATETIME());

        BEGIN TRANSACTION;

        /* 锁案件行：案件状态校验与“推进到接运中”在同一事务内完成 */
        SELECT @case_id = case_id, @case_status = case_status
        FROM dbo.service_case WITH (UPDLOCK, HOLDLOCK)
        WHERE case_no = @case_no;

        IF @case_id IS NULL
            THROW 52011, N'排班失败：案件不存在', 1;
        IF @case_status IN (N'已归档', N'已取消')
            THROW 52012, N'排班失败：案件已终结，不能再排接运', 1;

        SELECT @driver_id = employee_id
        FROM dbo.employee
        WHERE employee_name = @driver_name AND post = N'接运' AND is_active = 1;

        IF @driver_id IS NULL
            THROW 52013, N'排班失败：没有该接运司机，或其岗位不是接运/已停用', 1;

        /* 锁车辆资源行：同一辆车的并发排班在此排队，时段检查与插入在同一事务内 */
        SELECT @vehicle_id = resource_id, @vehicle_type = resource_type
        FROM dbo.resource_asset WITH (UPDLOCK, HOLDLOCK)
        WHERE resource_code = @vehicle_code AND is_active = 1;

        IF @vehicle_id IS NULL
            THROW 52014, N'排班失败：资源不存在或已停用', 1;
        IF @vehicle_type <> N'车辆'
            THROW 52015, N'排班失败：所选资源不是车辆', 1;
        IF @arrive_time IS NOT NULL AND @arrive_time < @depart_time
            THROW 52016, N'排班失败：到达时间早于出发时间', 1;

        /* 资源排期排他：持锁后检查，触发器兜底 */
        IF EXISTS (
            SELECT 1 FROM dbo.transport_run t
            WHERE t.vehicle_id = @vehicle_id
              AND t.depart_time IS NOT NULL
              AND ISNULL(@arrive_time, CONVERT(DATETIME2(3), '9999-12-31')) > t.depart_time
              AND @depart_time < ISNULL(t.arrive_time, CONVERT(DATETIME2(3), '9999-12-31'))
        )
            THROW 52017, N'排班失败：该车辆在所选时段已有接运任务（资源排期排他）', 1;

        INSERT dbo.transport_run (case_id, driver_id, vehicle_id, depart_time, arrive_time, plate_no)
        VALUES (@case_id, @driver_id, @vehicle_id, @depart_time, @arrive_time, @vehicle_code);

        SET @transport_id = SCOPE_IDENTITY();

        IF @case_status IN (N'受理', N'核验中')
            UPDATE dbo.service_case SET case_status = N'接运中' WHERE case_id = @case_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* 3.3 入柜/换柜：关闭上一条未出藏记录，再开一条新记录
   状态白名单：仅“受理 / 核验中 / 接运中 / 在馆保管 / 待火化”允许入柜（换柜）；
   已有火化记录的案件一律拒绝（如 K-2026-1102 已火化、状态停在待结算）。
   并发：事务内先锁案件行、再锁目标柜位，同一案件/同一柜位的并发操作串行执行 */
CREATE OR ALTER PROCEDURE dbo.usp_store_body
    @case_no     NVARCHAR(40),
    @locker_code NVARCHAR(40),
    @keeper_name NVARCHAR(50),
    @in_time     DATETIME2(3) = NULL,
    @custody_id  BIGINT       = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @case_id BIGINT, @case_status NVARCHAR(12),
                @locker_id BIGINT, @locker_type NVARCHAR(20), @keeper_id BIGINT,
                @err_msg NVARCHAR(2048);

        BEGIN TRANSACTION;

        /* 锁案件行：状态、火化记录、柜位占用与后续写入在同一事务内完成 */
        SELECT @case_id = case_id, @case_status = case_status
        FROM dbo.service_case WITH (UPDLOCK, HOLDLOCK)
        WHERE case_no = @case_no;

        IF @case_id IS NULL
            THROW 52021, N'入柜失败：案件不存在', 1;

        /* 明确允许入柜的状态白名单（原黑名单放行了“待结算/已结算”） */
        IF @case_status NOT IN (N'受理', N'核验中', N'接运中', N'在馆保管', N'待火化')
        BEGIN
            SET @err_msg = N'入柜失败：仅“受理/核验中/接运中/在馆保管/待火化”状态的案件允许入柜或换柜，当前状态为“' + @case_status + N'”';
            THROW 52022, @err_msg, 1;
        END

        /* 火化记录检查：已有火化记录的遗体不能再入柜（兜住状态与事实不一致的情况） */
        IF EXISTS (SELECT 1 FROM dbo.cremation_record WHERE case_id = @case_id)
            THROW 52027, N'入柜失败：该案件已有火化记录，遗体不能再入柜', 1;

        /* 锁目标柜位资源行：同一柜位的并发入柜在此排队 */
        SELECT @locker_id = resource_id, @locker_type = resource_type
        FROM dbo.resource_asset WITH (UPDLOCK, HOLDLOCK)
        WHERE resource_code = @locker_code AND is_active = 1;

        IF @locker_id IS NULL
            THROW 52023, N'入柜失败：柜位不存在或已停用', 1;
        IF @locker_type <> N'冷藏柜'
            THROW 52024, N'入柜失败：所选资源不是冷藏柜', 1;

        SELECT @keeper_id = employee_id
        FROM dbo.employee
        WHERE employee_name = @keeper_name AND is_active = 1;

        IF @keeper_id IS NULL
            THROW 52025, N'入柜失败：保管人不存在或已停用', 1;

        SET @in_time = ISNULL(@in_time, SYSDATETIME());

        /* 柜位是否已被占用（持锁后检查，触发器兜底） */
        IF EXISTS (
            SELECT 1 FROM dbo.custody_record k
            WHERE k.resource_id = @locker_id
              AND k.out_time IS NULL
        )
            THROW 52026, N'入柜失败：该冷藏柜当前已有遗体（柜位排他）', 1;

        /* 换柜：先把该案件当前在馆记录置为已出藏 */
        UPDATE dbo.custody_record
           SET out_time = @in_time
         WHERE case_id = @case_id AND out_time IS NULL;

        INSERT dbo.custody_record (case_id, resource_id, in_time, out_time, keeper_id)
        VALUES (@case_id, @locker_id, @in_time, NULL, @keeper_id);

        SET @custody_id = SCOPE_IDENTITY();

        UPDATE dbo.service_case SET case_status = N'在馆保管' WHERE case_id = @case_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* 3.4 火化办理：四项前置校验 + 落火化记录 + 推进案件状态
   并发：事务内锁定案件行，校验与写入同一事务；两个会话同时火化同一案件时，
   后到者等待首个事务提交后读到状态“已火化”，被 52032 拒绝，uq_cremation_case 再兜底 */
CREATE OR ALTER PROCEDURE dbo.usp_cremate
    @case_no       NVARCHAR(40),
    @operator_name NVARCHAR(50),
    @furnace_code  NVARCHAR(40),
    @cremate_time  DATETIME2(3) = NULL,
    @reviewer      NVARCHAR(50) = NULL,
    @cremation_id  BIGINT       = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @case_id BIGINT, @case_status NVARCHAR(12), @deceased_id BIGINT,
                @operator_id BIGINT, @furnace_id BIGINT, @furnace_type NVARCHAR(20);

        BEGIN TRANSACTION;

        /* 锁案件行：状态、火化唯一性、出藏、捐献释放与写入在同一事务内判断 */
        SELECT @case_id = case_id, @case_status = case_status, @deceased_id = deceased_id
        FROM dbo.service_case WITH (UPDLOCK, HOLDLOCK)
        WHERE case_no = @case_no;

        IF @case_id IS NULL
            THROW 52031, N'火化失败：案件不存在', 1;
        IF @case_status NOT IN (N'在馆保管', N'待火化')
            THROW 52032, N'火化失败：案件状态不是“在馆保管/待火化”', 1;
        IF EXISTS (SELECT 1 FROM dbo.cremation_record WHERE case_id = @case_id)
            THROW 52033, N'火化失败：该案件已有火化记录（一具遗体只能火化一次）', 1;

        IF NOT EXISTS (
            SELECT 1 FROM dbo.death_certificate
            WHERE deceased_id = @deceased_id AND verify_status = N'有效'
        )
            THROW 52034, N'火化失败：缺少有效死亡证明', 1;

        IF EXISTS (SELECT 1 FROM dbo.custody_record WHERE case_id = @case_id AND out_time IS NULL)
            THROW 52035, N'火化失败：遗体仍在柜，请先办理出藏', 1;

        IF EXISTS (
            SELECT 1 FROM dbo.donation_coordination
            WHERE case_id = @case_id AND dn_status IN (N'评估中', N'已同意')
        )
            THROW 52036, N'火化失败：器官/遗体捐献尚未取得释放证明', 1;

        SELECT @operator_id = employee_id
        FROM dbo.employee
        WHERE employee_name = @operator_name AND post = N'火化' AND is_active = 1;

        IF @operator_id IS NULL
            THROW 52037, N'火化失败：没有该火化工，或其岗位不是火化', 1;

        SELECT @furnace_id = resource_id, @furnace_type = resource_type
        FROM dbo.resource_asset
        WHERE resource_code = @furnace_code AND is_active = 1;

        IF @furnace_id IS NULL
            THROW 52038, N'火化失败：火化机不存在或已停用', 1;
        IF @furnace_type <> N'火化机'
            THROW 52039, N'火化失败：所选资源不是火化机', 1;

        SET @cremate_time = ISNULL(@cremate_time, SYSDATETIME());

        INSERT dbo.cremation_record (case_id, operator_id, furnace_id, furnace_no, cremate_time, reviewer)
        VALUES (@case_id, @operator_id, @furnace_id, @furnace_code, @cremate_time, @reviewer);

        SET @cremation_id = SCOPE_IDENTITY();

        UPDATE dbo.service_case SET case_status = N'已火化' WHERE case_id = @case_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* 3.5 收款结算：超额拒收，状态由触发器归位，全部有效账单结清后才推进案件状态
   并发：事务内先锁案件行、再锁账单行，收款条件与累加在同一事务内完成；
   同一案件的多笔并发收款（含同一笔尾款）在此排队，后到者基于先提交的结果判断 */
CREATE OR ALTER PROCEDURE dbo.usp_settle_bill
    @bill_no      NVARCHAR(40),
    @amount       DECIMAL(14,2),
    @bill_status  NVARCHAR(10) = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @bill_id BIGINT, @case_id BIGINT, @receivable DECIMAL(14,2),
                @received DECIMAL(14,2), @status_before NVARCHAR(10),
                @case_status NVARCHAR(12);

        /* 只用于定位案件（账单的 case_id 不会变更），真正的判断都在加锁之后 */
        SELECT @case_id = case_id FROM dbo.charge_bill WHERE bill_no = @bill_no;

        IF @case_id IS NULL
            THROW 52041, N'收款失败：账单不存在', 1;
        IF @amount IS NULL OR @amount <= 0
            THROW 52043, N'收款失败：收款金额必须大于 0', 1;

        BEGIN TRANSACTION;

        /* 锁案件行：同一案件的收款/归档串行执行，避免两笔账单各自结清却都没看到对方 */
        SELECT @case_status = case_status
        FROM dbo.service_case WITH (UPDLOCK, HOLDLOCK)
        WHERE case_id = @case_id;

        /* 在事务内、持锁读取账单：状态、应收、已收均基于最新已提交数据判断 */
        SELECT @bill_id = bill_id, @receivable = receivable,
               @received = received, @status_before = bill_status
        FROM dbo.charge_bill WITH (UPDLOCK, HOLDLOCK)
        WHERE bill_no = @bill_no;

        IF @bill_id IS NULL
            THROW 52041, N'收款失败：账单不存在', 1;
        IF @status_before IN (N'已作废', N'已退款')
            THROW 52042, N'收款失败：账单已作废或已退款，不能收款', 1;
        IF @received + @amount > @receivable
            THROW 52044, N'收款失败：收款后金额将超过应收金额', 1;

        /* 条件更新：除持锁读取外再带一次条件，杜绝在过期状态上累加 */
        UPDATE dbo.charge_bill
           SET received = received + @amount
         WHERE bill_id = @bill_id
           AND bill_status NOT IN (N'已作废', N'已退款')
           AND received + @amount <= receivable;

        IF @@ROWCOUNT = 0
            THROW 52045, N'收款失败：账单状态已变化，本次收款未入账', 1;

        /* 触发器已按金额归位状态，这里读回结果 */
        SELECT @bill_status = bill_status FROM dbo.charge_bill WHERE bill_id = @bill_id;

        /* 全部有效账单都结清（不再存在待结算/部分支付）之后，才推进案件状态；
           已作废、已退款账单不参与判断；案件更新与账单更新在同一事务内提交 */
        IF NOT EXISTS (
            SELECT 1 FROM dbo.charge_bill
            WHERE case_id = @case_id
              AND bill_status IN (N'待结算', N'部分支付')
        )
            UPDATE dbo.service_case
               SET case_status = N'已结算'
             WHERE case_id = @case_id
               AND case_status IN (N'已火化', N'待结算');

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* 3.6 案件归档：必须火化完成、账单清零、骨灰已处置去向明确
   并发：事务内锁定案件行，校验与写入同一事务；两个会话同时归档同一案件时，
   后到者等待后读到“已归档”被 52052 拒绝；与收款并发时按案件行锁串行 */
CREATE OR ALTER PROCEDURE dbo.usp_archive_case
    @case_no NVARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @case_id BIGINT, @case_status NVARCHAR(12), @ash_status NVARCHAR(10),
                @cremation_id BIGINT;

        BEGIN TRANSACTION;

        /* 锁案件行：状态、账单、骨灰去向与归档写入在同一事务内完成 */
        SELECT @case_id = case_id, @case_status = case_status
        FROM dbo.service_case WITH (UPDLOCK, HOLDLOCK)
        WHERE case_no = @case_no;

        IF @case_id IS NULL
            THROW 52051, N'归档失败：案件不存在', 1;
        IF @case_status = N'已归档'
            THROW 52052, N'归档失败：案件已归档', 1;
        IF @case_status = N'已取消'
            THROW 52053, N'归档失败：案件已取消', 1;

        SELECT @cremation_id = cremation_id FROM dbo.cremation_record WHERE case_id = @case_id;
        IF @cremation_id IS NULL
            THROW 52054, N'归档失败：尚无火化记录', 1;

        IF EXISTS (
            SELECT 1 FROM dbo.charge_bill
            WHERE case_id = @case_id
              AND bill_status IN (N'待结算', N'部分支付')
        )
            THROW 52055, N'归档失败：仍有未结清账单', 1;

        SELECT @ash_status = ash_status FROM dbo.ash_record WHERE cremation_id = @cremation_id;
        IF @ash_status IS NULL
            THROW 52056, N'归档失败：尚未建立骨灰档案', 1;
        IF @ash_status = N'待领取'
            THROW 52057, N'归档失败：骨灰仍待领取，去向未明', 1;

        UPDATE dbo.service_case
           SET case_status = N'已归档',
               close_time  = SYSDATETIME()
         WHERE case_id = @case_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* 3.7 案件时间线：查询型过程，把六类事实按时间排成一条线 */
CREATE OR ALTER PROCEDURE dbo.usp_case_timeline
    @case_no NVARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.service_case WHERE case_no = @case_no)
    BEGIN
        THROW 52061, N'查询失败：案件不存在', 1;
    END

    SELECT timeline_time, event_type, detail
    FROM (
        SELECT sc.accept_time AS timeline_time, N'受理' AS event_type,
               N'案件 ' + sc.case_no + N' 受理' AS detail
        FROM dbo.service_case sc WHERE sc.case_no = @case_no

        UNION ALL

        SELECT t.depart_time, N'接运',
               N'司机 ' + e.employee_name + N' 车辆 ' + ISNULL(t.plate_no, N'')
        FROM dbo.transport_run t
        JOIN dbo.service_case sc ON sc.case_id = t.case_id
        JOIN dbo.employee e ON e.employee_id = t.driver_id
        WHERE sc.case_no = @case_no AND t.depart_time IS NOT NULL

        UNION ALL

        SELECT k.in_time, N'入柜',
               N'柜位 ' + ra.resource_code
        FROM dbo.custody_record k
        JOIN dbo.service_case sc ON sc.case_id = k.case_id
        JOIN dbo.resource_asset ra ON ra.resource_id = k.resource_id
        WHERE sc.case_no = @case_no

        UNION ALL

        SELECT k.out_time, N'出藏',
               N'柜位 ' + ra.resource_code
        FROM dbo.custody_record k
        JOIN dbo.service_case sc ON sc.case_id = k.case_id
        JOIN dbo.resource_asset ra ON ra.resource_id = k.resource_id
        WHERE sc.case_no = @case_no AND k.out_time IS NOT NULL

        UNION ALL

        SELECT cr.cremate_time, N'火化',
               N'火化机 ' + ISNULL(cr.furnace_no, N'') + N' 审核 ' + ISNULL(cr.reviewer, N'')
        FROM dbo.cremation_record cr
        JOIN dbo.service_case sc ON sc.case_id = cr.case_id
        WHERE sc.case_no = @case_no AND cr.cremate_time IS NOT NULL

        UNION ALL

        SELECT b.created_at, N'开单',
               b.bill_no + N' 应收 ' + CONVERT(NVARCHAR(20), b.receivable)
        FROM dbo.charge_bill b
        JOIN dbo.service_case sc ON sc.case_id = b.case_id
        WHERE sc.case_no = @case_no
    ) t
    ORDER BY timeline_time;
END
GO

PRINT N'7 个存储过程创建完成';
GO

/* ============================================================
   4. 自检：对象清单与依赖核对
   ============================================================ */

PRINT N'--- 4.1 视图 ---';
SELECT o.name AS 视图名,
       (SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = o.object_id) AS 列数
FROM sys.objects o
WHERE o.type = 'V' AND o.schema_id = SCHEMA_ID(N'dbo')
ORDER BY o.name;

PRINT N'--- 4.2 触发器 ---';
SELECT t.name AS 触发器名, OBJECT_NAME(t.parent_id) AS 所属表, t.is_instead_of_trigger AS 是否INSTEAD_OF
FROM sys.triggers t
WHERE t.parent_id IN (SELECT object_id FROM sys.objects WHERE type = 'U')
ORDER BY t.name;

PRINT N'--- 4.3 存储过程及参数数 ---';
SELECT p.name AS 过程名,
       (SELECT COUNT(*) FROM sys.parameters pa WHERE pa.object_id = p.object_id) AS 参数数
FROM sys.procedures p
WHERE p.schema_id = SCHEMA_ID(N'dbo')
ORDER BY p.name;

PRINT N'--- 4.4 视图/过程依赖的表（抽样：案件全景） ---';
SELECT DISTINCT OBJECT_NAME(d.referenced_id) AS 引用对象
FROM sys.sql_expression_dependencies d
WHERE d.referencing_id = OBJECT_ID(N'dbo.vw_case_overview')
ORDER BY 1;
GO
