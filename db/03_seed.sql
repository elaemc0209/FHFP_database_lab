/* ============================================================
   示例数据脚本（实验内容 5）
   目标：SQL Server 2019+
   执行：sqlcmd -S localhost -E -d FHFP_DB -b -I -f 65001 -i 03_seed.sql   （需先执行 01_tables.sql）

   ★ 重置开关（默认关闭）
   ----------------------------------------------------------------
   开关是下方“重置开关”一节的变量 @RESET_EXISTING，默认 0：
     - 0（默认）：只做空库初始化。17 张表全部为空时正常装载；
                  库中已有任何一行数据时，在删除任何数据之前停止并抛出 53001，原有数据保持不变。
     - 1（显式启用）：先清空 17 张表并重置自增，再整体装载，可重复执行。
   需要清空重建时，把 @RESET_EXISTING 改为 1 后再执行本脚本。
   整批装载在单个事务内完成（XACT_ABORT ON）：任何一步出错整批回滚，不会留下半套数据。

   数据集同时满足两个要求：
     (1) 覆盖一条完整业务流程：受理 → 核验 → 接运 → 在馆保管 → 火化 → 骨灰 → 结算 → 归档；
     (2) 覆盖主要异常分支：证明补发、换柜、合同改版、部分支付、押金退款、账单作废、
         案件取消、遗体外运、捐献释放/驳回/评估中、无名遗体、舆情投诉、归档后二次立案。

   场景清单
   ----------------------------------------------------------------
   S1  K-2026-1101  完整主干（正常死亡，火化后骨灰当场领取，全额结算并归档）
   S2  K-2026-1102  器官捐献已释放 + 冷藏 1 日后火化 + 骨灰寄存（含转格续期）+ 账单部分支付
   S3  K-2026-1103  无名遗体：死亡证明原证注销后补发 + 在馆换柜（未出藏记录代表当前在馆）
   S4  K-2026-1104  合同改版 v1→v2（追加大厅租用）+ 案件停在“待火化”
   S5  K-2026-1105  12345 舆情投诉但已办结，案件正常归档
   S6  K-2026-1106  案件取消：家属改外地办理、遗体外运、账单作废、捐献协调被驳回
   S7  K-2026-1107  在途未归：接运车已出发、到达时间为空，案件停在“接运中”，无合同
   S8  K-2026-1108  一次业务两张账单：主账单结清 + 预交押金全额退款，骨灰已安葬
   S9  K-2026-1109  同一逝者（王秀兰）归档后二次立案：骨灰迁出合葬
   ----------------------------------------------------------------
   共 9 个场景，装载后 17 张表共 156 行。
   ============================================================ */

USE FHFP_DB;
GO

SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET XACT_ABORT ON;
GO

/* ---------- 0. 重置开关与前置检查 ---------- */

/* 重置开关：0 = 关闭（默认，只允许空库初始化）；1 = 显式启用（允许清空 17 张表后重建） */
DECLARE @RESET_EXISTING BIT = 0;

/* 17 张业务表中任意一张有数据即视为非空 */
DECLARE @has_data BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.employee)
                           OR EXISTS (SELECT 1 FROM dbo.resource_asset)
                           OR EXISTS (SELECT 1 FROM dbo.service_item)
                           OR EXISTS (SELECT 1 FROM dbo.client)
                           OR EXISTS (SELECT 1 FROM dbo.deceased)
                           OR EXISTS (SELECT 1 FROM dbo.death_certificate)
                           OR EXISTS (SELECT 1 FROM dbo.service_case)
                           OR EXISTS (SELECT 1 FROM dbo.contract)
                           OR EXISTS (SELECT 1 FROM dbo.contract_item)
                           OR EXISTS (SELECT 1 FROM dbo.transport_run)
                           OR EXISTS (SELECT 1 FROM dbo.custody_record)
                           OR EXISTS (SELECT 1 FROM dbo.cremation_record)
                           OR EXISTS (SELECT 1 FROM dbo.ash_record)
                           OR EXISTS (SELECT 1 FROM dbo.ash_storage)
                           OR EXISTS (SELECT 1 FROM dbo.charge_bill)
                           OR EXISTS (SELECT 1 FROM dbo.complaint)
                           OR EXISTS (SELECT 1 FROM dbo.donation_coordination)
                          THEN 1 ELSE 0 END;

/* 非空库 + 开关关闭：删除前停止，不执行任何写操作 */
IF @has_data = 1 AND @RESET_EXISTING = 0
    THROW 53001, N'示例数据未装载：库中已有数据。为防止误删，默认不允许清空重建；如确需重置，请把脚本开头的 @RESET_EXISTING 改为 1 后重新执行。', 1;

BEGIN TRAN;

/* ---------- 0.2 清空既有示例数据（子表 → 父表；仅显式启用重置时执行） ---------- */
IF @RESET_EXISTING = 1
BEGIN
    PRINT N'>> 已启用重置：清空 17 张表并重置自增';
    DELETE FROM dbo.donation_coordination;
    DELETE FROM dbo.complaint;
    DELETE FROM dbo.ash_storage;
    DELETE FROM dbo.ash_record;
    DELETE FROM dbo.cremation_record;
    DELETE FROM dbo.custody_record;
    DELETE FROM dbo.transport_run;
    DELETE FROM dbo.charge_bill;
    DELETE FROM dbo.contract_item;
    DELETE FROM dbo.contract;
    DELETE FROM dbo.service_case;
    DELETE FROM dbo.death_certificate;
    DELETE FROM dbo.deceased;
    DELETE FROM dbo.client;
    DELETE FROM dbo.service_item;
    DELETE FROM dbo.resource_asset;
    DELETE FROM dbo.employee;

    DBCC CHECKIDENT ('dbo.employee', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.resource_asset', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.service_item', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.client', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.deceased', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.death_certificate', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.service_case', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.contract', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.transport_run', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.custody_record', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.cremation_record', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.ash_record', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.ash_storage', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.charge_bill', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.complaint', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.donation_coordination', RESEED, 0) WITH NO_INFOMSGS;
END
ELSE
    PRINT N'>> 空库初始化：未启用重置，跳过清空';

/* ---------- 1. 基础主数据 ---------- */
PRINT N'>> 1 员工 / 资源 / 服务项目';

INSERT INTO dbo.employee (employee_name, post, is_active) VALUES
    (N'赵敏', N'接待', 1),
    (N'孙立', N'接运', 1),
    (N'周文', N'接运', 1),
    (N'吴静', N'整容', 1),
    (N'郑海', N'火化', 1),
    (N'冯娟', N'财务', 1),
    (N'何蕾', N'档案', 1),
    (N'高远', N'管理', 1),
    (N'马涛', N'接运', 0);      -- 已离职：历史接运记录仍可引用

DECLARE @e_zhao BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'赵敏');
DECLARE @e_sun  BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'孙立');
DECLARE @e_zhou BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'周文');
DECLARE @e_wu   BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'吴静');
DECLARE @e_zheng BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'郑海');
DECLARE @e_feng BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'冯娟');
DECLARE @e_he   BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'何蕾');
DECLARE @e_gao  BIGINT = (SELECT employee_id FROM dbo.employee WHERE employee_name = N'高远');

INSERT INTO dbo.resource_asset (resource_code, resource_type, location) VALUES
    (N'VH-01', N'车辆',   N'殡仪车库 1 号位'),
    (N'VH-02', N'车辆',   N'殡仪车库 2 号位'),
    (N'CC-01', N'冷藏柜', N'一号冷藏间 A 区'),
    (N'CC-02', N'冷藏柜', N'一号冷藏间 A 区'),
    (N'CC-03', N'冷藏柜', N'二号冷藏间 B 区'),
    (N'LH-01', N'礼厅',   N'追思楼一层（60 座）'),
    (N'LH-02', N'礼厅',   N'怀恩楼二层（180 座）'),
    (N'FH-01', N'火化机', N'火化车间一线'),
    (N'FH-02', N'火化机', N'火化车间二线'),
    (N'GW-A-013', N'格位', N'骨灰楼 A 区 1 排 013 号'),
    (N'GW-A-014', N'格位', N'骨灰楼 A 区 1 排 014 号');

DECLARE @r_vh01 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'VH-01');
DECLARE @r_vh02 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'VH-02');
DECLARE @r_cc01 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'CC-01');
DECLARE @r_cc02 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'CC-02');
DECLARE @r_cc03 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'CC-03');
DECLARE @r_lh01 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'LH-01');
DECLARE @r_lh02 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'LH-02');
DECLARE @r_fh01 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'FH-01');
DECLARE @r_fh02 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'FH-02');
DECLARE @r_gw13 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'GW-A-013');
DECLARE @r_gw14 BIGINT = (SELECT resource_id FROM dbo.resource_asset WHERE resource_code = N'GW-A-014');

-- 收费项目按 2026 年政策分为基础（政府定价）与非基础（自愿选择）
INSERT INTO dbo.service_item (item_code, item_name, category, unit, unit_price, effective_from) VALUES
    (N'JC-01', N'遗体接运',             N'基础',   N'次',  320.00, '2026-01-01'),
    (N'JC-02', N'遗体抬运（含上下车）', N'基础',   N'次',  120.00, '2026-01-01'),
    (N'GL-01', N'遗体冷藏存放',         N'基础',   N'日',   60.00, '2026-01-01'),
    (N'ZF-01', N'遗体整容化妆',         N'非基础', N'次',  480.00, '2026-01-01'),
    (N'LH-01', N'礼厅租用（追思厅）',   N'非基础', N'场',  600.00, '2026-01-01'),
    (N'LH-02', N'礼厅租用（怀恩厅）',   N'非基础', N'场', 1200.00, '2026-01-01'),
    (N'HH-01', N'遗体火化',             N'基础',   N'具',  780.00, '2026-01-01'),
    (N'HH-02', N'火化加急预约',         N'非基础', N'次',  300.00, '2026-01-01'),
    (N'GH-01', N'骨灰盒（松鹤·普通）',  N'非基础', N'个',  380.00, '2026-01-01'),
    (N'GH-02', N'骨灰寄存',             N'非基础', N'年',  240.00, '2026-01-01'),
    (N'GH-03', N'骨灰迁出服务',         N'非基础', N'次',  800.00, '2026-01-01'),
    (N'YS-01', N'遗体外运',             N'非基础', N'次', 1500.00, '2026-01-01');

DECLARE @i_jc01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'JC-01');
DECLARE @i_jc02 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'JC-02');
DECLARE @i_gl01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'GL-01');
DECLARE @i_zf01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'ZF-01');
DECLARE @i_lh01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'LH-01');
DECLARE @i_lh02 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'LH-02');
DECLARE @i_hh01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'HH-01');
DECLARE @i_hh02 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'HH-02');
DECLARE @i_gh01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'GH-01');
DECLARE @i_gh02 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'GH-02');
DECLARE @i_gh03 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'GH-03');
DECLARE @i_ys01 BIGINT = (SELECT item_id FROM dbo.service_item WHERE item_code = N'YS-01');

/* ---------- 2. 委托人 / 逝者 / 死亡证明 ---------- */
PRINT N'>> 2 委托人 / 逝者 / 死亡证明';

INSERT INTO dbo.client (client_name, id_card_no, phone, relation) VALUES
    (N'王建国', N'330106195803124512', N'13905710001', N'子女'),
    (N'陈立',   N'330102198102084321', N'13805710002', N'子女'),
    (N'李淑珍', N'330103195512034567', N'13705710003', N'配偶'),
    (N'张伟',   N'330104199003012345', N'13605710004', N'其他'),
    (N'刘芳',   N'330105198807156789', N'13505710005', N'子女'),
    (N'沈磊',   N'330106199211223344', N'13405710006', N'子女'),
    (N'杭州市救助管理站', N'12330100MB0R000001', N'0571-88012345', N'其他'),
    (N'钱勇',   N'330108197704051234', N'13305710007', N'兄弟姐妹');

DECLARE @c_wang BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'王建国');
DECLARE @c_chen BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'陈立');
DECLARE @c_li   BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'李淑珍');
DECLARE @c_zhang BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'张伟');
DECLARE @c_liu  BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'刘芳');
DECLARE @c_shen BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'沈磊');
DECLARE @c_jzz  BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'杭州市救助管理站');
DECLARE @c_qian BIGINT = (SELECT client_id FROM dbo.client WHERE client_name = N'钱勇');

INSERT INTO dbo.deceased (deceased_name, id_card_no, gender, death_time, death_place) VALUES
    (N'王秀兰', N'330106194302101234', N'女',   '2026-11-17 21:40:00', N'杭州市第一人民医院'),
    (N'陈国强', N'330102197801054321', N'男',   '2026-11-25 07:15:00', N'德胜快速路东向西方向（道路交通事故）'),
    (N'无名氏', NULL,                 N'未知', '2026-11-28 06:00:00', N'钱塘区沿江大道江堤'),
    (N'李茂林', N'330103193809124567', N'男',   '2026-12-02 13:20:00', N'拱墅区小河街道住所内'),
    (N'张德宝', N'330104194706302345', N'男',   '2026-12-05 05:50:00', N'杭州市中医院'),
    (N'刘桂英', N'330105193905186789', N'女',   '2026-12-07 22:10:00', N'西湖区北山街道住所内'),
    (N'沈志远', N'330106198511223344', N'男',   '2026-12-09 19:00:00', N'浙江大学医学院附属第二医院'),
    (N'钱秋水', N'330108194511051234', N'女',   '2026-12-07 02:30:00', N'上城区彭埠街道住所内');

DECLARE @d_wang BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'王秀兰');
DECLARE @d_chen BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'陈国强');
DECLARE @d_wuming BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'无名氏');
DECLARE @d_li   BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'李茂林');
DECLARE @d_zhang BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'张德宝');
DECLARE @d_liu  BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'刘桂英');
DECLARE @d_shen BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'沈志远');
DECLARE @d_qian BIGINT = (SELECT deceased_id FROM dbo.deceased WHERE deceased_name = N'钱秋水');

INSERT INTO dbo.death_certificate (deceased_id, cert_no, cert_type, issuer, issue_date, verify_status) VALUES
    (@d_wang,   N'HZ1-2026-0451',  N'正常死亡',   N'杭州市第一人民医院', '2026-11-18', N'有效'),
    (@d_chen,   N'HZGA-2026-0312', N'非正常死亡', N'杭州市公安局交通警察支队', '2026-11-25', N'有效'),
    -- S3：原证信息有误已注销，次日补发新证生效
    (@d_wuming, N'QT-2026-0088',   N'非正常死亡', N'杭州市公安局钱塘区分局', '2026-11-28', N'已注销'),
    (@d_wuming, N'QT-2026-0095',   N'非正常死亡', N'杭州市公安局钱塘区分局', '2026-11-29', N'有效'),
    (@d_li,     N'GS-2026-0677',   N'正常死亡',   N'拱墅区小河街道社区卫生服务中心', '2026-12-02', N'有效'),
    (@d_zhang,  N'HZZY-2026-1024', N'正常死亡',   N'杭州市中医院', '2026-12-05', N'有效'),
    (@d_liu,    N'XH-2026-0233',   N'正常死亡',   N'西湖区北山街道社区卫生服务中心', '2026-12-08', N'有效'),
    (@d_shen,   N'Z2-2026-0781',   N'正常死亡',   N'浙江大学医学院附属第二医院', '2026-12-09', N'有效'),
    (@d_qian,   N'SC-2026-0199',   N'正常死亡',   N'上城区彭埠街道社区卫生服务中心', '2026-12-07', N'有效');

/* ---------- 3. 服务案件（9 件，覆盖流程各状态） ---------- */
PRINT N'>> 3 服务案件';

INSERT INTO dbo.service_case (case_no, deceased_id, lead_client_id, case_status, accept_time, close_time) VALUES
    -- S1 完整主干，已归档
    (N'K-2026-1101', @d_wang,   @c_wang,  N'已归档',   '2026-11-17 22:30:00', '2026-11-21 16:00:00'),
    -- S2 捐献释放后火化，账单未结清
    (N'K-2026-1102', @d_chen,   @c_chen,  N'待结算',   '2026-11-25 09:00:00', NULL),
    -- S3 无名遗体在馆保管中（换柜后未出藏）
    (N'K-2026-1103', @d_wuming, @c_jzz,   N'在馆保管', '2026-11-28 07:30:00', NULL),
    -- S4 合同改版后待火化
    (N'K-2026-1104', @d_li,     @c_li,    N'待火化',   '2026-12-02 14:30:00', NULL),
    -- S5 有舆情投诉但已办结归档
    (N'K-2026-1105', @d_zhang,  @c_zhang, N'已归档',   '2026-12-05 07:40:00', '2026-12-06 18:00:00'),
    -- S6 家属撤回、改外地办理，案件取消
    (N'K-2026-1106', @d_liu,    @c_liu,   N'已取消',   '2026-12-07 23:00:00', '2026-12-08 10:30:00'),
    -- S7 接运车在途，到达时间未知
    (N'K-2026-1107', @d_shen,   @c_shen,  N'接运中',   '2026-12-09 19:30:00', NULL),
    -- S8 主账单结清 + 押金退款，骨灰已安葬
    (N'K-2026-1108', @d_qian,   @c_qian,  N'已结算',   '2026-12-07 03:10:00', NULL),
    -- S9 同一逝者归档后再立案（骨灰迁出合葬）
    (N'K-2026-1109', @d_wang,   @c_wang,  N'受理',     '2026-12-12 09:20:00', NULL);

DECLARE @k1101 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1101');
DECLARE @k1102 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1102');
DECLARE @k1103 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1103');
DECLARE @k1104 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1104');
DECLARE @k1105 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1105');
DECLARE @k1106 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1106');
DECLARE @k1107 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1107');
DECLARE @k1108 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1108');
DECLARE @k1109 BIGINT = (SELECT case_id FROM dbo.service_case WHERE case_no = N'K-2026-1109');

/* ---------- 4. 合同与明细 ---------- */
PRINT N'>> 4 合同 / 明细';

INSERT INTO dbo.contract (contract_no, case_id, sign_date, contract_amount, version_no) VALUES
    (N'HT-2026-1101',    @k1101, '2026-11-18', 2260.00, 1),
    (N'HT-2026-1102',    @k1102, '2026-11-25', 1960.00, 1),
    (N'HT-2026-1103',    @k1103, '2026-11-28', 1220.00, 1),   -- 政府兜底，费用待结算
    (N'HT-2026-1104',    @k1104, '2026-12-02', 2320.00, 1),   -- S4 首版
    (N'HT-2026-1104-R2', @k1104, '2026-12-03', 3520.00, 2),   -- S4 改版：追加怀恩厅
    (N'HT-2026-1105',    @k1105, '2026-12-05', 2260.00, 1),
    (N'HT-2026-1106',    @k1106, '2026-12-07', 1820.00, 1),   -- 取消前已签约
    (N'HT-2026-1108',    @k1108, '2026-12-07', 2440.00, 1),
    (N'HT-2026-1109',    @k1109, '2026-12-12',  800.00, 1);   -- 迁出服务

DECLARE @ht1101 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1101');
DECLARE @ht1102 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1102');
DECLARE @ht1103 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1103');
DECLARE @ht1104v1 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1104');
DECLARE @ht1104v2 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1104-R2');
DECLARE @ht1105 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1105');
DECLARE @ht1106 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1106');
DECLARE @ht1108 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1108');
DECLARE @ht1109 BIGINT = (SELECT contract_id FROM dbo.contract WHERE contract_no = N'HT-2026-1109');

-- 单价快照写入签约时价格，日后调价不影响历史合同
INSERT INTO dbo.contract_item (contract_id, item_id, quantity, unit_price_snapshot) VALUES
    -- S1：接运 320 + 抬运 120 + 冷藏 3 日 180 + 整容 480 + 火化 780 + 骨灰盒 380 = 2260
    (@ht1101, @i_jc01, 1, 320.00), (@ht1101, @i_jc02, 1, 120.00), (@ht1101, @i_gl01, 3, 60.00),
    (@ht1101, @i_zf01, 1, 480.00), (@ht1101, @i_hh01, 1, 780.00), (@ht1101, @i_gh01, 1, 380.00),
    -- S2：接运 320 + 抬运 120 + 冷藏 1 日 60 + 火化 780 + 加急 300 + 骨灰盒 380 = 1960
    (@ht1102, @i_jc01, 1, 320.00), (@ht1102, @i_jc02, 1, 120.00), (@ht1102, @i_gl01, 1, 60.00),
    (@ht1102, @i_hh01, 1, 780.00), (@ht1102, @i_hh02, 1, 300.00), (@ht1102, @i_gh01, 1, 380.00),
    -- S3：接运 320 + 冷藏 2 日 120 + 火化 780 = 1220（整容暂未做）
    (@ht1103, @i_jc01, 1, 320.00), (@ht1103, @i_gl01, 2, 60.00), (@ht1103, @i_hh01, 1, 780.00),
    -- S4 v1：接运 320 + 抬运 120 + 冷藏 4 日 240 + 整容 480 + 火化 780 + 骨灰盒 380 = 2320
    (@ht1104v1, @i_jc01, 1, 320.00), (@ht1104v1, @i_jc02, 1, 120.00), (@ht1104v1, @i_gl01, 4, 60.00),
    (@ht1104v1, @i_zf01, 1, 480.00), (@ht1104v1, @i_hh01, 1, 780.00), (@ht1104v1, @i_gh01, 1, 380.00),
    -- S4 v2：在 v1 基础上追加怀恩厅 1200 = 3520
    (@ht1104v2, @i_jc01, 1, 320.00), (@ht1104v2, @i_jc02, 1, 120.00), (@ht1104v2, @i_gl01, 4, 60.00),
    (@ht1104v2, @i_zf01, 1, 480.00), (@ht1104v2, @i_hh01, 1, 780.00), (@ht1104v2, @i_gh01, 1, 380.00),
    (@ht1104v2, @i_lh02, 1, 1200.00),
    -- S5：2260，与 S1 同价位
    (@ht1105, @i_jc01, 1, 320.00), (@ht1105, @i_jc02, 1, 120.00), (@ht1105, @i_gl01, 3, 60.00),
    (@ht1105, @i_zf01, 1, 480.00), (@ht1105, @i_hh01, 1, 780.00), (@ht1105, @i_gh01, 1, 380.00),
    -- S6：外运 1500 + 接运 320 = 1820
    (@ht1106, @i_ys01, 1, 1500.00), (@ht1106, @i_jc01, 1, 320.00),
    -- S8：接运 320 + 抬运 120 + 冷藏 2 日 120 + 整容 480 + 火化 780 + 骨灰盒 380 + 寄存 1 年 240 = 2440
    (@ht1108, @i_jc01, 1, 320.00), (@ht1108, @i_jc02, 1, 120.00), (@ht1108, @i_gl01, 2, 60.00),
    (@ht1108, @i_zf01, 1, 480.00), (@ht1108, @i_hh01, 1, 780.00), (@ht1108, @i_gh01, 1, 380.00),
    (@ht1108, @i_gh02, 1, 240.00),
    -- S9：骨灰迁出 800
    (@ht1109, @i_gh03, 1, 800.00);

/* ---------- 5. 接运 ---------- */
PRINT N'>> 5 接运任务';

INSERT INTO dbo.transport_run (case_id, driver_id, vehicle_id, depart_time, arrive_time, plate_no) VALUES
    (@k1101, @e_sun,  @r_vh01, '2026-11-18 08:30:00', '2026-11-18 10:05:00', N'浙A·9F231'),
    (@k1102, @e_zhou, @r_vh02, '2026-11-25 12:30:00', '2026-11-25 13:20:00', N'浙A·9F232'),
    (@k1103, @e_sun,  @r_vh01, '2026-11-28 08:00:00', '2026-11-28 08:45:00', N'浙A·9F231'),
    (@k1104, @e_zhou, @r_vh02, '2026-12-02 13:30:00', '2026-12-02 14:20:00', N'浙A·9F232'),
    (@k1105, @e_sun,  @r_vh01, '2026-12-05 06:30:00', '2026-12-05 07:10:00', N'浙A·9F231'),
    (@k1106, @e_zhou, @r_vh02, '2026-12-07 23:00:00', '2026-12-07 23:50:00', N'浙A·9F232'),
    -- S7：已出发、尚未到达（到达时间未知，属正常的在途状态）
    (@k1107, @e_sun,  @r_vh02, '2026-12-09 20:10:00', NULL,                  N'浙A·9F232'),
    (@k1108, @e_zhou, @r_vh01, '2026-12-07 21:40:00', '2026-12-07 22:30:00', N'浙A·9F231');

/* ---------- 6. 在馆保管 ---------- */
PRINT N'>> 6 遗体保管';

INSERT INTO dbo.custody_record (case_id, resource_id, in_time, out_time, keeper_id) VALUES
    (@k1101, @r_cc01, '2026-11-18 10:40:00', '2026-11-20 07:30:00', @e_zhao),
    (@k1102, @r_cc02, '2026-11-25 13:50:00', '2026-11-26 08:00:00', @e_zhao),
    -- S3：先在 CC-03，因柜位检修换至 CC-01，第二条未出藏 → 当前在馆
    (@k1103, @r_cc03, '2026-11-28 09:00:00', '2026-11-29 20:00:00', @e_zhao),
    (@k1103, @r_cc01, '2026-11-29 20:00:00', NULL,                  @e_zhao),
    -- S4：待火化，仍在柜
    (@k1104, @r_cc02, '2026-12-02 15:00:00', NULL,                  @e_zhao),
    (@k1105, @r_cc03, '2026-12-05 08:00:00', '2026-12-06 07:00:00', @e_zhao),
    (@k1108, @r_cc03, '2026-12-07 21:00:00', '2026-12-08 07:00:00', @e_zhao);

/* ---------- 7. 火化与骨灰 ---------- */
PRINT N'>> 7 火化 / 骨灰 / 寄存';

INSERT INTO dbo.cremation_record (case_id, operator_id, furnace_id, furnace_no, cremate_time, reviewer) VALUES
    (@k1101, @e_zheng, @r_fh01, N'1', '2026-11-20 09:30:00', N'高远'),
    (@k1102, @e_zheng, @r_fh02, N'2', '2026-11-26 09:00:00', N'高远'),
    (@k1105, @e_zheng, @r_fh01, N'1', '2026-12-06 09:00:00', N'高远'),
    (@k1108, @e_zheng, @r_fh02, N'2', '2026-12-08 09:30:00', N'高远');

DECLARE @cr1101 BIGINT = (SELECT cremation_id FROM dbo.cremation_record WHERE case_id = @k1101);
DECLARE @cr1102 BIGINT = (SELECT cremation_id FROM dbo.cremation_record WHERE case_id = @k1102);
DECLARE @cr1105 BIGINT = (SELECT cremation_id FROM dbo.cremation_record WHERE case_id = @k1105);
DECLARE @cr1108 BIGINT = (SELECT cremation_id FROM dbo.cremation_record WHERE case_id = @k1108);

INSERT INTO dbo.ash_record (cremation_id, ash_no, weight_g, seal_no, ash_status) VALUES
    (@cr1101, N'ASH-2026-1101', 2480.00, N'SEAL-1101', N'已领取'),   -- S1 当场交付
    (@cr1102, N'ASH-2026-1102', 2350.00, N'SEAL-1102', N'已寄存'),   -- S2 转入骨灰楼
    (@cr1105, N'ASH-2026-1105', 2210.00, N'SEAL-1105', N'已领取'),
    (@cr1108, N'ASH-2026-1108', 1860.00, N'SEAL-1108', N'已安葬');   -- S8 直接安葬，未寄存

DECLARE @a1102 BIGINT = (SELECT ash_id FROM dbo.ash_record WHERE ash_no = N'ASH-2026-1102');

-- S2：先寄存 A-014，一年后转格并续期至 A-013（当前使用中的记录 end_date 为空）
INSERT INTO dbo.ash_storage (ash_id, resource_id, start_date, end_date, manager_id) VALUES
    (@a1102, @r_gw14, '2026-11-27', '2027-11-26', @e_he),
    (@a1102, @r_gw13, '2027-11-26', NULL,         @e_he);

/* ---------- 8. 结算账单 ---------- */
PRINT N'>> 8 账单';

INSERT INTO dbo.charge_bill (bill_no, case_id, receivable, received, bill_status, created_at) VALUES
    (N'BILL-2026-1101',    @k1101, 2260.00, 2260.00, N'已结清',   '2026-11-20 11:00:00'),
    (N'BILL-2026-1102',    @k1102, 1960.00, 1000.00, N'部分支付', '2026-11-26 11:00:00'),  -- S2 家属先付 1000
    (N'BILL-2026-1105',    @k1105, 2260.00, 2260.00, N'已结清',   '2026-12-06 11:30:00'),
    (N'BILL-2026-1106',    @k1106, 1820.00,    0.00, N'已作废',   '2026-12-08 09:00:00'),  -- S6 取消后作废
    (N'BILL-2026-1108',    @k1108, 2440.00, 2440.00, N'已结清',   '2026-12-08 11:00:00'),
    (N'BILL-2026-1108-YJ', @k1108, 1000.00, 1000.00, N'已退款',   '2026-12-07 04:00:00');  -- S8 预交押金原路退回

/* ---------- 9. 异常与辅助：捐献协调、投诉舆情 ---------- */
PRINT N'>> 9 捐献协调 / 投诉';

INSERT INTO dbo.donation_coordination
    (case_id, donation_type, consent_source, ethics_review_no, witness_count, coordinator_id,
     receiving_org, release_cert_no, dn_status, released_at) VALUES
    -- S2：器官捐献，已完成伦理审查与实际获取，取得释放证明后方进入火化
    (@k1102, N'器官',
     N'生前在中国人体器官捐献志愿登记系统登记（登记编号 3301-2026-8817）',
     N'伦理审字〔2026〕第 112 号', 2, @e_gao,
     N'浙江大学医学院附属第一医院 器官移植中心', N'REL-2026-0112', N'已释放', '2026-11-25 11:00:00'),
    -- S6：家属提出遗体捐献，未取得全体近亲属同意，协调被驳回
    (@k1106, N'遗体', N'配偶提出，两名子女反对，未形成一致意见',
     NULL, 1, @e_gao, NULL, NULL, N'已驳回', NULL),
    -- S7：角膜捐献评估中，尚未取得释放证明
    (@k1107, N'组织', N'配偶与子女一致同意（现场签署《人体组织捐献知情同意书》）',
     NULL, 2, @e_gao, N'浙江大学医学院附属第二医院 眼科', NULL, N'评估中', NULL);

INSERT INTO dbo.complaint
    (case_id, channel, category, handler_id, result, is_public_opinion, created_at, closed_at) VALUES
    -- S5：12345 转办的舆情件，24 小时内办结
    (@k1105, N'12345', N'冷藏保管温度异议', @e_gao,
     N'调阅冷藏间温控记录与监控，11-05 至 11-06 柜温 3.2—4.1 ℃ 符合要求；已当面向家属出示记录并说明，家属表示理解',
     1, '2026-12-06 10:20:00', '2026-12-06 17:00:00'),
    -- 与具体案件无关的收费咨询，只留痕不改案件状态
    (NULL, N'电话', N'收费政策咨询', @e_feng,
     N'已说明基础服务执行政府定价、非基础服务由家属自愿选择并在合同中逐项确认',
     0, '2026-11-22 09:15:00', '2026-11-22 09:40:00'),
    -- S3：无名遗体寻亲信息发布，仍在跟进
    (@k1103, N'网络', N'无名遗体寻亲', @e_he,
     N'已在市级民政寻亲平台与“杭州殡葬”公众号发布协查信息，同步比对失踪人口库',
     0, '2026-11-30 15:00:00', NULL);

COMMIT TRAN;
PRINT N'>> 示例数据装载完成';

/* ============================================================
   四、装载结果自检（与装载同一批，未装载时不会执行到这里）
   ============================================================ */

/* 4.1 各表行数 */
SELECT N'员工' AS 表名, COUNT(*) AS 行数 FROM dbo.employee
UNION ALL SELECT N'资源设施', COUNT(*) FROM dbo.resource_asset
UNION ALL SELECT N'服务项目', COUNT(*) FROM dbo.service_item
UNION ALL SELECT N'委托人', COUNT(*) FROM dbo.client
UNION ALL SELECT N'逝者', COUNT(*) FROM dbo.deceased
UNION ALL SELECT N'死亡证明', COUNT(*) FROM dbo.death_certificate
UNION ALL SELECT N'服务案件', COUNT(*) FROM dbo.service_case
UNION ALL SELECT N'合同', COUNT(*) FROM dbo.contract
UNION ALL SELECT N'合同明细', COUNT(*) FROM dbo.contract_item
UNION ALL SELECT N'接运任务', COUNT(*) FROM dbo.transport_run
UNION ALL SELECT N'保管记录', COUNT(*) FROM dbo.custody_record
UNION ALL SELECT N'火化记录', COUNT(*) FROM dbo.cremation_record
UNION ALL SELECT N'骨灰档案', COUNT(*) FROM dbo.ash_record
UNION ALL SELECT N'骨灰寄存', COUNT(*) FROM dbo.ash_storage
UNION ALL SELECT N'账单', COUNT(*) FROM dbo.charge_bill
UNION ALL SELECT N'投诉', COUNT(*) FROM dbo.complaint
UNION ALL SELECT N'捐献协调', COUNT(*) FROM dbo.donation_coordination
ORDER BY 表名;

/* 4.2 业务流程总览：一条记录看清每件案子走到哪一步 */
SELECT
    c.case_no                                AS 案件号,
    d.deceased_name                          AS 逝者,
    c.case_status                            AS 案件状态,
    (SELECT COUNT(*) FROM dbo.contract x WHERE x.case_id = c.case_id)            AS 合同版本数,
    (SELECT COUNT(*) FROM dbo.custody_record r
     WHERE r.case_id = c.case_id AND r.out_time IS NULL)                           AS 未出藏记录数,
    CASE WHEN EXISTS (SELECT 1 FROM dbo.cremation_record cr WHERE cr.case_id = c.case_id)
         THEN N'已火化' ELSE N'未火化' END                                        AS 火化,
    ISNULL((SELECT a.ash_status FROM dbo.ash_record a
            JOIN dbo.cremation_record cr ON cr.cremation_id = a.cremation_id
            WHERE cr.case_id = c.case_id), N'—')                                  AS 骨灰状态,
    ISNULL((SELECT CAST(b.receivable AS VARCHAR(20)) + N' / ' + CAST(b.received AS VARCHAR(20))
                   + N'（' + b.bill_status + N'）'
            FROM dbo.charge_bill b WHERE b.case_id = c.case_id
            ORDER BY b.bill_id OFFSET 0 ROWS FETCH NEXT 1 ROWS ONLY), N'未出账')  AS 首张账单_应收实收,
    ISNULL(CONVERT(VARCHAR(16), c.close_time, 120), N'—')                        AS 关闭时间
FROM dbo.service_case c
JOIN dbo.deceased d ON d.deceased_id = c.deceased_id
ORDER BY c.case_no;

/* 4.3 一致性自检：三项都应为 0，否则说明示例数据自相矛盾 */
SELECT
    (SELECT COUNT(*) FROM (
        SELECT ct.case_id, ct.contract_amount,
               (SELECT SUM(ci.quantity * ci.unit_price_snapshot)
                FROM dbo.contract_item ci WHERE ci.contract_id = ct.contract_id) AS detail_sum
        FROM dbo.contract ct
        WHERE ct.version_no = (SELECT MAX(version_no) FROM dbo.contract v WHERE v.case_id = ct.case_id)
    ) t WHERE t.detail_sum <> t.contract_amount)                        AS 合同金额与明细不符,
    (SELECT COUNT(*) FROM dbo.service_case c
     WHERE c.case_status NOT IN (N'已归档', N'已取消')
       AND NOT EXISTS (SELECT 1 FROM dbo.death_certificate dc
                       WHERE dc.deceased_id = c.deceased_id AND dc.verify_status = N'有效'))
                                                                        AS 在办案件缺有效死亡证明,
    (SELECT COUNT(*) FROM dbo.cremation_record cr
     WHERE NOT EXISTS (SELECT 1 FROM dbo.custody_record cu
                       WHERE cu.case_id = cr.case_id AND cu.out_time IS NOT NULL))  AS 火化前无出藏记录;
