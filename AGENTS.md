# AGENTS.md

本 repo 是 **hr 專案的資料庫實驗場**:AI 直接連線操作 Supabase(PostgreSQL)做查詢、驗證、schema/計薪實驗。
正式應用程式碼在 `../hr`;本 repo **只碰 DB、不放前端/應用**。開工前先讀本檔;細節規則放 `.kiro/steering/*`(`auto` 載入,省 token)。

## 用途與邊界

- **做什麼**:連 dev/prod DB 跑 SQL、檢視 schema、驗證資料/計薪假設、起草 migration 草案。
- **不做什麼**:不放前端、不重建 hr 應用;正式 migration 仍以 `../hr/supabase/migrations` 為單一真實來源,本 repo 只產「草案」,確認後再搬回 hr 走正式部署流程。
- **現行 schema 概覽**:見 `docs/schema.md`(由 live DB 產生的快照;可重新產生)。
- **業務名詞**:見 `docs/glossary.md`。

## 連線(dev / prod)

- 憑證在 `.env.dev` / `.env.prod`(已由 hr 複製真實值、已 gitignore,**已授權使用、勿印出值/勿提交**)。
- **「select」= 查詢 DB,預設對 prod 跑**(唯讀、安全)。老闆說「select …」或要某筆資料時,直接對 **prod**(`vdvcysrbxxfonylodkrk`,ap-southeast-1)執行查詢,不需再問對哪個環境。
- **「update」= 修改 DB,預設對 prod 跑**。老闆說「update …」要改某筆資料時,直接對 **prod** 執行(已授權,不需再問環境);仍須先一句話說明「將改什麼、影響哪些列」,`drop`/`truncate`/大量刪改等破壞性動作仍先確認。append-only 表(如 `time_punches`)依其機制改(作廢+修正筆),不硬繞 guard。
- **例外**:`/ledger` 每日記帳、`/delivery-payout` 外送平台撥款記帳直接寫 prod 的 `ledger_entries`(已授權),仍須先列明細等 zawa 回 yes。
- **其餘寫入 / 破壞性 / 實驗動作仍預設 dev**(`xdznbojweiyvfaeuwjaj`,ap-southeast-2)。
- psql 走 pooler(dev 直連為 IPv6 本機連不到)。**連線指令、載入 env 的寫法見 `.kiro/steering/db-connect.md`**。

## DB 安全(最高優先)

- **寫入預設 dev、唯讀 select 預設 prod**:破壞性/寫入/實驗動作一律先在 dev;唯讀查詢(select)直接對 prod;**但老闆說「update …」= 對 prod 修改(已授權)**,仍先說明將改什麼;破壞性動作仍先確認。
- **additive 原則**:規則見全域 `rules/USER.md`(repoManager,每個 session 自動載入)。本 repo 補充:參數以新增帶生效年月的一筆取代修改。
- **破壞性動作先確認**:`drop`/`truncate`、改 RLS/權限、大量 update/delete、`git push --force`、`reset --hard` 等,先說明風險並取得老闆確認。
- **例外**:`/ledger` 每日記帳、`/delivery-payout` 外送平台撥款記帳直接寫 prod 的 `ledger_entries`(已授權),仍須先列明細等 zawa 回 yes。
- **唯讀查詢可直接跑**;寫入(含 dev)先說明將改什麼。
- **金鑰**:`service_role` 僅後端用,不進前端/版控;真實值只在 `.env.*`。個資(身分證/銀行/PIN)不外流至日誌或第三方。
- 完整規範見 `.kiro/steering/db-safety.md`(`auto`)。

## 慣例

- 資料表/欄位 `snake_case`;金額以**整數(新台幣元)**;時間存 UTC、顯示 Asia/Taipei。
- 文件/說明用繁體中文,SQL 識別符用英文。
- **`/ledger` 簡寫**(zawa 慣用,不必再問):`現`=cash、`信`=信用卡 `creditcard`、`line`=`linepay`。信用卡收入與現金同式:`spend_date`=當日、`sale_date`=null。`支 名稱 N`=現金支出、`invoice_status`=pending。其餘規則見 `/ledger` skill。
- 實驗性 SQL/產出放 `tmp/` 或 `dumps/`(已 gitignore,不進版控、不讀入 context)。
- 文件力求精簡:每次都要讀的放本檔,其餘細節放 `auto` steering,避免重複、省 token。

## 收尾檢查(close session)

當老闆說「close session / 收工 / 結束這個 session」時,依序:
1. **結清手邊**:列出本 session 未辦事項(未跑完的查詢、暫緩/TODO、未回覆問題),先處理或向老闆確認,再往下。
2. **檢查文件結構可否更省 token**:評估去重、分層(細節移到 `auto` steering);有可優化處提建議讓老闆決定,**不擅自大改**。
3. **文件與現況一致性**:核對 `AGENTS.md`、`docs/schema.md`、`.kiro/steering/*` 是否與 live DB / `../hr` migrations 相符,有落差就補正或回報。
4. **純文件變更直接 commit & push**:本 session 若只動不影響資料的文件(`AGENTS.md`、`docs/`、`.kiro/steering/*`、`README.md`),收尾時直接 `git add -A && git commit && git push`(已授權,不需再問)。**若含實際 DB 寫入/migration 則不適用**,照 DB 安全與部署流程處理。
