/* ============================================================
   殡仪馆全流程管理系统 —— 表结构脚本（17 张表，与 E-R 图 16 实体 + 1 中间表一致）
   目标：SQL Server 2019
   执行：sqlcmd -S localhost -E -b -f 65001 -i 01_tables.sql
   约定：
     - 主键 BIGINT IDENTITY
     - 金额 DECIMAL(14,2)，时间 DATETIME2(3)，文本 NVARCHAR
     - 枚举值用 CHECK 约束固化
     - “部分唯一”（并行有效案件、当前有效死亡证明）用过滤唯一索引实现，过滤条件只引用基列
   ============================================================ */

USE FHFP_DB;
GO

/* 计算列上的过滤索引要求这两个选项为 ON；显式设置，避免依赖客户端默认值 */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
GO

/* ---------- 1. 基础主数据 ---------- */

-- 员工：岗位决定权限，接运/火化/保管/寄存等作业均引用
CREATE TABLE dbo.employee (
    employee_id   BIGINT IDENTITY(1,1) NOT NULL,
    employee_name NVARCHAR(50)  NOT NULL,
    post          NVARCHAR(30)  NOT NULL,   -- 接待/接运/整容/火化/财务/档案/管理
    is_active     BIT           NOT NULL CONSTRAINT df_employee_active DEFAULT (1),
    created_at    DATETIME2(3)  NOT NULL CONSTRAINT df_employee_created DEFAULT (SYSDATETIME()),
    CONSTRAINT pk_employee PRIMARY KEY (employee_id),
    CONSTRAINT ck_employee_post CHECK (post IN (N'接待', N'接运', N'整容', N'火化', N'财务', N'档案', N'管理'))
);
GO

-- 资源设施：车辆/冷藏柜/礼厅/火化机/骨灰格位统一建模，靠 resource_type 区分
CREATE TABLE dbo.resource_asset (
    resource_id   BIGINT IDENTITY(1,1) NOT NULL,
    resource_code NVARCHAR(40)  NOT NULL,
    resource_type NVARCHAR(20)  NOT NULL,
    location      NVARCHAR(100) NULL,
    is_active     BIT           NOT NULL CONSTRAINT df_resource_active DEFAULT (1),
    created_at    DATETIME2(3)  NOT NULL CONSTRAINT df_resource_created DEFAULT (SYSDATETIME()),
    CONSTRAINT pk_resource PRIMARY KEY (resource_id),
    CONSTRAINT uq_resource_code UNIQUE (resource_code),
    CONSTRAINT ck_resource_type CHECK (resource_type IN (N'车辆', N'冷藏柜', N'礼厅', N'火化机', N'格位'))
);
GO

-- 服务项目：项目类别区分基础/非基础，对应 2026 年收费政策的强制分类
CREATE TABLE dbo.service_item (
    item_id     BIGINT IDENTITY(1,1) NOT NULL,
    item_code   NVARCHAR(30)   NOT NULL,
    item_name   NVARCHAR(80)   NOT NULL,
    category    NVARCHAR(10)   NOT NULL,     -- 基础 / 非基础
    unit        NVARCHAR(20)   NOT NULL CONSTRAINT df_item_unit DEFAULT (N'项'),
    unit_price  DECIMAL(14,2)  NOT NULL,
    effective_from DATE        NOT NULL CONSTRAINT df_item_from DEFAULT ('2026-01-01'),
    effective_to   DATE        NULL,
    CONSTRAINT pk_service_item PRIMARY KEY (item_id),
    CONSTRAINT uq_item_code UNIQUE (item_code),
    CONSTRAINT ck_item_category CHECK (category IN (N'基础', N'非基础')),
    CONSTRAINT ck_item_price CHECK (unit_price >= 0),
    CONSTRAINT ck_item_period CHECK (effective_to IS NULL OR effective_to >= effective_from)
);
GO

/* ---------- 2. 人员与逝者主档 ---------- */

-- 委托人（丧事承办人）：与逝者关系是骨灰交付核验的关键字段
CREATE TABLE dbo.client (
    client_id    BIGINT IDENTITY(1,1) NOT NULL,
    client_name  NVARCHAR(50)  NOT NULL,
    id_card_no   NVARCHAR(32)  NULL,
    phone        NVARCHAR(32)  NULL,
    relation     NVARCHAR(20)  NULL,         -- 配偶/子女/父母/其他
    created_at   DATETIME2(3)  NOT NULL CONSTRAINT df_client_created DEFAULT (SYSDATETIME()),
    CONSTRAINT pk_client PRIMARY KEY (client_id),
    CONSTRAINT ck_client_relation CHECK (relation IS NULL OR relation IN (N'配偶', N'子女', N'父母', N'兄弟姐妹', N'其他'))
);
GO

-- 逝者主档：与案件分离，支持后续迁葬等二次业务
CREATE TABLE dbo.deceased (
    deceased_id   BIGINT IDENTITY(1,1) NOT NULL,
    deceased_name NVARCHAR(50)  NOT NULL,
    id_card_no    NVARCHAR(32)  NULL,        -- 无证情形允许为空（新生儿/无名遗体）
    gender        NVARCHAR(4)   NULL,
    death_time    DATETIME2(3)  NULL,
    death_place   NVARCHAR(200) NULL,
    created_at    DATETIME2(3)  NOT NULL CONSTRAINT df_deceased_created DEFAULT (SYSDATETIME()),
    CONSTRAINT pk_deceased PRIMARY KEY (deceased_id),
    CONSTRAINT ck_deceased_gender CHECK (gender IS NULL OR gender IN (N'男', N'女', N'未知'))
);
GO

-- 死亡证明：一个逝者可有多份（补发/重签/公安出具），任一时点仅一份“有效”
CREATE TABLE dbo.death_certificate (
    cert_id       BIGINT IDENTITY(1,1) NOT NULL,
    deceased_id   BIGINT        NOT NULL,
    cert_no       NVARCHAR(64)  NOT NULL,
    cert_type     NVARCHAR(20)  NOT NULL,
    issuer        NVARCHAR(200) NOT NULL,
    issue_date    DATE          NOT NULL,
    verify_status NVARCHAR(10)  NOT NULL CONSTRAINT df_cert_status DEFAULT (N'有效'),
    created_at    DATETIME2(3)  NOT NULL CONSTRAINT df_cert_created DEFAULT (SYSDATETIME()),
    CONSTRAINT pk_death_certificate PRIMARY KEY (cert_id),
    CONSTRAINT fk_cert_deceased FOREIGN KEY (deceased_id) REFERENCES dbo.deceased (deceased_id),
    CONSTRAINT uq_cert_no UNIQUE (issuer, cert_no),
    CONSTRAINT ck_cert_type CHECK (cert_type IN (N'正常死亡', N'非正常死亡', N'境外死亡')),
    CONSTRAINT ck_cert_status CHECK (verify_status IN (N'有效', N'已注销', N'已作废'))
);
GO

-- 同一逝者当前只能有一份有效死亡证明
CREATE UNIQUE INDEX ux_cert_one_active
    ON dbo.death_certificate (deceased_id)
    WHERE verify_status = N'有效';
GO

/* ---------- 3. 业务主线：案件 ---------- */

-- 服务案件：全流程聚合根
CREATE TABLE dbo.service_case (
    case_id        BIGINT IDENTITY(1,1) NOT NULL,
    case_no        NVARCHAR(40)  NOT NULL,
    deceased_id    BIGINT        NOT NULL,
    lead_client_id BIGINT        NOT NULL,   -- 主承办人
    case_status    NVARCHAR(12)  NOT NULL CONSTRAINT df_case_status DEFAULT (N'受理'),
    accept_time    DATETIME2(3)  NOT NULL CONSTRAINT df_case_accept DEFAULT (SYSDATETIME()),
    close_time     DATETIME2(3)  NULL,
    CONSTRAINT pk_service_case PRIMARY KEY (case_id),
    CONSTRAINT uq_case_no UNIQUE (case_no),
    CONSTRAINT fk_case_deceased FOREIGN KEY (deceased_id) REFERENCES dbo.deceased (deceased_id),
    CONSTRAINT fk_case_client FOREIGN KEY (lead_client_id) REFERENCES dbo.client (client_id),
    CONSTRAINT ck_case_status CHECK (case_status IN
        (N'受理', N'核验中', N'接运中', N'在馆保管', N'待火化', N'已火化', N'待结算', N'已结算', N'已归档', N'已取消')),
    CONSTRAINT ck_case_close CHECK (close_time IS NULL OR close_time >= accept_time)
);
GO

-- 同一机构（本库单机构）同一逝者不得同时存在两个未终结案件
CREATE UNIQUE INDEX ux_case_one_active
    ON dbo.service_case (deceased_id)
    WHERE case_status <> N'已归档' AND case_status <> N'已取消';
GO

/* ---------- 4. 合同与服务项目明细 ---------- */

CREATE TABLE dbo.contract (
    contract_id   BIGINT IDENTITY(1,1) NOT NULL,
    contract_no   NVARCHAR(40)   NOT NULL,
    case_id       BIGINT         NOT NULL,
    sign_date     DATE           NOT NULL,
    contract_amount DECIMAL(14,2) NOT NULL CONSTRAINT df_contract_amount DEFAULT (0),
    version_no    INT            NOT NULL CONSTRAINT df_contract_version DEFAULT (1),
    CONSTRAINT pk_contract PRIMARY KEY (contract_id),
    CONSTRAINT uq_contract_no UNIQUE (contract_no),
    CONSTRAINT uq_contract_case_version UNIQUE (case_id, version_no),
    CONSTRAINT fk_contract_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT ck_contract_amount CHECK (contract_amount >= 0),
    CONSTRAINT ck_contract_version CHECK (version_no >= 1)
);
GO

-- 合同明细：M:N 转换而来，单价快照锁住签约时价格
CREATE TABLE dbo.contract_item (
    contract_id       BIGINT        NOT NULL,
    item_id           BIGINT        NOT NULL,
    quantity          DECIMAL(10,2) NOT NULL CONSTRAINT df_ci_qty DEFAULT (1),
    unit_price_snapshot DECIMAL(14,2) NOT NULL,
    CONSTRAINT pk_contract_item PRIMARY KEY (contract_id, item_id),
    CONSTRAINT fk_ci_contract FOREIGN KEY (contract_id) REFERENCES dbo.contract (contract_id),
    CONSTRAINT fk_ci_item FOREIGN KEY (item_id) REFERENCES dbo.service_item (item_id),
    CONSTRAINT ck_ci_qty CHECK (quantity > 0),
    CONSTRAINT ck_ci_price CHECK (unit_price_snapshot >= 0)
);
GO

/* ---------- 5. 执行链：接运 → 保管 → 火化 → 骨灰 ---------- */

CREATE TABLE dbo.transport_run (
    transport_id BIGINT IDENTITY(1,1) NOT NULL,
    case_id      BIGINT        NOT NULL,
    driver_id    BIGINT        NOT NULL,
    vehicle_id   BIGINT        NOT NULL,
    depart_time  DATETIME2(3)  NULL,
    arrive_time  DATETIME2(3)  NULL,
    plate_no     NVARCHAR(20)  NULL,
    CONSTRAINT pk_transport_run PRIMARY KEY (transport_id),
    CONSTRAINT fk_transport_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT fk_transport_driver FOREIGN KEY (driver_id) REFERENCES dbo.employee (employee_id),
    CONSTRAINT fk_transport_vehicle FOREIGN KEY (vehicle_id) REFERENCES dbo.resource_asset (resource_id),
    CONSTRAINT ck_transport_time CHECK (arrive_time IS NULL OR depart_time IS NULL OR arrive_time >= depart_time)
);
GO

-- 遗体保管：存放位置随换柜变化，每次一条；未出藏记录才代表“当前在馆”
CREATE TABLE dbo.custody_record (
    custody_id BIGINT IDENTITY(1,1) NOT NULL,
    case_id    BIGINT       NOT NULL,
    resource_id BIGINT      NOT NULL,        -- 冷藏柜
    in_time    DATETIME2(3) NOT NULL CONSTRAINT df_custody_in DEFAULT (SYSDATETIME()),
    out_time   DATETIME2(3) NULL,
    keeper_id  BIGINT       NOT NULL,
    CONSTRAINT pk_custody_record PRIMARY KEY (custody_id),
    CONSTRAINT fk_custody_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT fk_custody_resource FOREIGN KEY (resource_id) REFERENCES dbo.resource_asset (resource_id),
    CONSTRAINT fk_custody_keeper FOREIGN KEY (keeper_id) REFERENCES dbo.employee (employee_id),
    CONSTRAINT ck_custody_time CHECK (out_time IS NULL OR out_time >= in_time)
);
GO

CREATE INDEX ix_custody_case ON dbo.custody_record (case_id, in_time);
GO

CREATE TABLE dbo.cremation_record (
    cremation_id BIGINT IDENTITY(1,1) NOT NULL,
    case_id      BIGINT       NOT NULL,
    operator_id  BIGINT       NOT NULL,
    furnace_id   BIGINT       NOT NULL,
    furnace_no   NVARCHAR(20) NULL,
    cremate_time DATETIME2(3) NULL,
    reviewer     NVARCHAR(50) NULL,
    CONSTRAINT pk_cremation_record PRIMARY KEY (cremation_id),
    CONSTRAINT uq_cremation_case UNIQUE (case_id),          -- 一具遗体只能火化一次
    CONSTRAINT fk_cremation_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT fk_cremation_operator FOREIGN KEY (operator_id) REFERENCES dbo.employee (employee_id),
    CONSTRAINT fk_cremation_furnace FOREIGN KEY (furnace_id) REFERENCES dbo.resource_asset (resource_id)
);
GO

CREATE TABLE dbo.ash_record (
    ash_id       BIGINT IDENTITY(1,1) NOT NULL,
    cremation_id BIGINT        NOT NULL,
    ash_no       NVARCHAR(40)  NOT NULL,
    weight_g     DECIMAL(8,2)  NULL,
    seal_no      NVARCHAR(40)  NULL,
    ash_status   NVARCHAR(10)  NOT NULL CONSTRAINT df_ash_status DEFAULT (N'待领取'),
    CONSTRAINT pk_ash_record PRIMARY KEY (ash_id),
    CONSTRAINT uq_ash_cremation UNIQUE (cremation_id),      -- 一次火化只产出一份骨灰
    CONSTRAINT uq_ash_no UNIQUE (ash_no),
    CONSTRAINT fk_ash_cremation FOREIGN KEY (cremation_id) REFERENCES dbo.cremation_record (cremation_id),
    CONSTRAINT ck_ash_status CHECK (ash_status IN (N'待领取', N'已领取', N'已寄存', N'已安葬', N'已处置')),
    CONSTRAINT ck_ash_weight CHECK (weight_g IS NULL OR weight_g >= 0)
);
GO

-- 骨灰寄存：格位随取出/续期/转格变化，与骨灰 1:N
CREATE TABLE dbo.ash_storage (
    storage_id BIGINT IDENTITY(1,1) NOT NULL,
    ash_id     BIGINT       NOT NULL,
    resource_id BIGINT      NOT NULL,        -- 格位
    start_date DATE         NOT NULL,
    end_date   DATE         NULL,
    manager_id BIGINT       NOT NULL,
    CONSTRAINT pk_ash_storage PRIMARY KEY (storage_id),
    CONSTRAINT fk_storage_ash FOREIGN KEY (ash_id) REFERENCES dbo.ash_record (ash_id),
    CONSTRAINT fk_storage_resource FOREIGN KEY (resource_id) REFERENCES dbo.resource_asset (resource_id),
    CONSTRAINT fk_storage_manager FOREIGN KEY (manager_id) REFERENCES dbo.employee (employee_id),
    CONSTRAINT ck_storage_period CHECK (end_date IS NULL OR end_date >= start_date)
);
GO

CREATE INDEX ix_storage_ash ON dbo.ash_storage (ash_id, start_date);
GO

/* ---------- 6. 资金 ---------- */

CREATE TABLE dbo.charge_bill (
    bill_id     BIGINT IDENTITY(1,1) NOT NULL,
    bill_no     NVARCHAR(40)   NOT NULL,
    case_id     BIGINT         NOT NULL,
    receivable  DECIMAL(14,2)  NOT NULL CONSTRAINT df_bill_recv DEFAULT (0),
    received    DECIMAL(14,2)  NOT NULL CONSTRAINT df_bill_paid DEFAULT (0),
    bill_status NVARCHAR(10)   NOT NULL CONSTRAINT df_bill_status DEFAULT (N'待结算'),
    created_at  DATETIME2(3)   NOT NULL CONSTRAINT df_bill_created DEFAULT (SYSDATETIME()),
    CONSTRAINT pk_charge_bill PRIMARY KEY (bill_id),
    CONSTRAINT uq_bill_no UNIQUE (bill_no),
    CONSTRAINT fk_bill_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT ck_bill_amount CHECK (receivable >= 0 AND received >= 0),
    CONSTRAINT ck_bill_status CHECK (bill_status IN (N'待结算', N'部分支付', N'已结清', N'已退款', N'已作废'))
);
GO

CREATE INDEX ix_bill_case ON dbo.charge_bill (case_id, bill_status);
GO

/* ---------- 7. 异常与辅助对象 ---------- */

-- 投诉：不改变案件主状态，独立留痕
CREATE TABLE dbo.complaint (
    complaint_id BIGINT IDENTITY(1,1) NOT NULL,
    case_id      BIGINT        NULL,          -- 允许与具体案件无关的投诉
    channel      NVARCHAR(20)  NOT NULL,
    category     NVARCHAR(30)  NULL,
    handler_id   BIGINT        NULL,
    result       NVARCHAR(500) NULL,
    is_public_opinion BIT      NOT NULL CONSTRAINT df_complaint_pub DEFAULT (0),
    created_at   DATETIME2(3)  NOT NULL CONSTRAINT df_complaint_created DEFAULT (SYSDATETIME()),
    closed_at    DATETIME2(3)  NULL,
    CONSTRAINT pk_complaint PRIMARY KEY (complaint_id),
    CONSTRAINT fk_complaint_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT fk_complaint_handler FOREIGN KEY (handler_id) REFERENCES dbo.employee (employee_id),
    CONSTRAINT ck_complaint_channel CHECK (channel IN (N'电话', N'现场', N'网络', N'12345', N'其他')),
    CONSTRAINT ck_complaint_time CHECK (closed_at IS NULL OR closed_at >= created_at)
);
GO

-- 捐献协调：未取得释放证明不得进入火化，由触发器与状态字段双重把关
CREATE TABLE dbo.donation_coordination (
    donation_id    BIGINT IDENTITY(1,1) NOT NULL,
    case_id        BIGINT        NOT NULL,
    donation_type  NVARCHAR(10)  NOT NULL,
    consent_source NVARCHAR(100) NULL,
    ethics_review_no NVARCHAR(60) NULL,
    witness_count  INT           NULL,
    coordinator_id BIGINT        NULL,
    receiving_org  NVARCHAR(200) NULL,
    release_cert_no NVARCHAR(60) NULL,
    dn_status      NVARCHAR(10)  NOT NULL CONSTRAINT df_donation_status DEFAULT (N'评估中'),
    released_at    DATETIME2(3)  NULL,
    CONSTRAINT pk_donation PRIMARY KEY (donation_id),
    CONSTRAINT fk_donation_case FOREIGN KEY (case_id) REFERENCES dbo.service_case (case_id),
    CONSTRAINT fk_donation_coordinator FOREIGN KEY (coordinator_id) REFERENCES dbo.employee (employee_id),
    CONSTRAINT ck_donation_type CHECK (donation_type IN (N'器官', N'遗体', N'组织')),
    CONSTRAINT ck_donation_status CHECK (dn_status IN (N'评估中', N'已同意', N'已驳回', N'已释放', N'已终止')),
    CONSTRAINT ck_donation_witness CHECK (witness_count IS NULL OR witness_count >= 0),
    CONSTRAINT ck_donation_release CHECK (
        (dn_status = N'已释放' AND release_cert_no IS NOT NULL AND released_at IS NOT NULL)
        OR dn_status <> N'已释放')
);
GO

CREATE INDEX ix_donation_case ON dbo.donation_coordination (case_id, dn_status);
GO

PRINT N'17 张表创建完成';
GO

/* ---------- 表注释（扩展属性） ---------- */
EXEC sys.sp_addextendedproperty N'MS_Description', N'员工（岗位决定权限）', N'SCHEMA', N'dbo', N'TABLE', N'employee';
EXEC sys.sp_addextendedproperty N'MS_Description', N'资源设施（车辆/冷藏柜/礼厅/火化机/格位）', N'SCHEMA', N'dbo', N'TABLE', N'resource_asset';
EXEC sys.sp_addextendedproperty N'MS_Description', N'服务项目（基础/非基础）', N'SCHEMA', N'dbo', N'TABLE', N'service_item';
EXEC sys.sp_addextendedproperty N'MS_Description', N'委托人（丧事承办人）', N'SCHEMA', N'dbo', N'TABLE', N'client';
EXEC sys.sp_addextendedproperty N'MS_Description', N'逝者主档', N'SCHEMA', N'dbo', N'TABLE', N'deceased';
EXEC sys.sp_addextendedproperty N'MS_Description', N'死亡证明（补发/重签形成历史链）', N'SCHEMA', N'dbo', N'TABLE', N'death_certificate';
EXEC sys.sp_addextendedproperty N'MS_Description', N'服务案件（全流程聚合根）', N'SCHEMA', N'dbo', N'TABLE', N'service_case';
EXEC sys.sp_addextendedproperty N'MS_Description', N'合同（按版本留痕）', N'SCHEMA', N'dbo', N'TABLE', N'contract';
EXEC sys.sp_addextendedproperty N'MS_Description', N'合同明细（M:N 转换，含单价快照）', N'SCHEMA', N'dbo', N'TABLE', N'contract_item';
EXEC sys.sp_addextendedproperty N'MS_Description', N'接运任务', N'SCHEMA', N'dbo', N'TABLE', N'transport_run';
EXEC sys.sp_addextendedproperty N'MS_Description', N'遗体保管（存放位置与保管人）', N'SCHEMA', N'dbo', N'TABLE', N'custody_record';
EXEC sys.sp_addextendedproperty N'MS_Description', N'火化记录（一具遗体仅一次）', N'SCHEMA', N'dbo', N'TABLE', N'cremation_record';
EXEC sys.sp_addextendedproperty N'MS_Description', N'骨灰档案', N'SCHEMA', N'dbo', N'TABLE', N'ash_record';
EXEC sys.sp_addextendedproperty N'MS_Description', N'骨灰寄存（格位与管理员）', N'SCHEMA', N'dbo', N'TABLE', N'ash_storage';
EXEC sys.sp_addextendedproperty N'MS_Description', N'账单', N'SCHEMA', N'dbo', N'TABLE', N'charge_bill';
EXEC sys.sp_addextendedproperty N'MS_Description', N'投诉与舆情', N'SCHEMA', N'dbo', N'TABLE', N'complaint';
EXEC sys.sp_addextendedproperty N'MS_Description', N'捐献协调', N'SCHEMA', N'dbo', N'TABLE', N'donation_coordination';
GO
