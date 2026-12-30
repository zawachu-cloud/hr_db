---
name: ledger
description: 每日記帳:把老闆貼的當日收入(現金 / LINE Pay)與支出寫進 prod 的 ledger_entries。當 zawa 貼「12/2 收入:現金…, linepay…」或說「記帳進 db」時使用。也支援「LINE Pay 手續費 11 月 發票號 金額、發票號 金額」(LINE Pay 月手續費)、「代墊 品名 N」(負責人代墊)與查某撥還日要匯多少給負責人。建議每天開新 session,用 code agent(sonnet)執行。用法:/ledger <當日收支>。
---

# 每日記帳(寫進 prod `ledger_entries`)

要記的內容:$ARGUMENTS

> 資料模型與規則來源:`$HOME/orca/projects/hr/docs/daily-expenses.md` §2、§7(規則文件留在 hr,不複製)。本檔只寫操作步驟。
> 這是**正式帳**:一律先列明細等 zawa 回 yes 才寫入。

## 0. 連線與資安

- prod 專案 `vdvcysrbxxfonylodkrk`,用 `psql` + `.env.prod` 的 `SUPABASE_DB_URL`(`postgres` 角色,繞過 RLS)。
- 在 hr_db 根目錄執行。連線寫法同 `.kiro/steering/db-connect.md`:prod 的 `SUPABASE_DB_URL` 本身即 pooler,直接用。每次 shell 呼叫都是獨立 shell,每次都重新載入:
  ```bash
  set -a; . ./.env.prod; set +a
  psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -X -q 2>&1 <<'SQL' | sed -E 's#://[^@]*@#://***@#g'
  -- SQL
  SQL
  ```
- 不印出 `.env.prod` 內容、連線字串、token;錯誤訊息一律經上面的 `sed` 遮罩。
- 不建暫存檔(即使 `tmp/` 已 gitignore,也不放含連線資訊或敏感內容的檔),SQL 一律用 heredoc。
- 回報不帶員工個資。

### DB 會擋的錯

`ledger_entries` 的規則由資料庫強制(hr 的 0055)。違規時整批 rollback,錯誤訊息含規則名(例如 `ledger_entries_transfer_no_category`)。常見的:收入或轉帳帶發票狀態或代墊、轉帳帶類別、金額為負、`period_ym` 不是 `YYYY-MM`、佣金 / 收費筆綁的收入不同店或不是收入(`ledger_entries_linked_*`)。遇到就回報 zawa,不改成別的組合硬塞。規則全文見 `$HOME/orca/projects/hr/docs/daily-expenses.md` §2「資料庫寫入規則(0055)」。

稽核由觸發器自動寫入 `audit_logs`(本機 psql 寫入時 `actor` 為 null、`diff.source` 為 `direct`),skill 不手寫 `audit_logs`。

## 1. 解析輸入 → 明細

預設規則(輸入有註明就照註明,例如「宜承4100 銀行 已收發票」):

| 輸入 | direction | payment_method | spend_date | sale_date | category | note | invoice_status |
|------|-----------|----------------|-----------|-----------|----------|------|----------------|
| 收入 現金 N | in | cash | 該日 | null | null | null | null |
| 收入 linepay N | in | linepay | 入帳日(見 §2) | 該日 | null | null | null |
| LINE Pay 手續費 M 月 發票號 N、發票號 N(月手續費,見下) | out | linepay | 歸屬月 5 號 | null | 「手續費」 | `LINE Pay 手續費 M 月（發票號 N + 發票號 N）` | received |
| 其他「名稱 N元」 | out | cash | 該日 | null | null | 名稱照打的字 | pending |
| 代墊 品名 N | out | bank | 撥還日(§2) | null | null | 品名照打 | pending |

共同欄位:`store_id` = 唯一那間店(查 `stores`;有多間店時問 zawa)、`period_ym` = 該日(銷售日 / 購買日)當月、`payee` = null、`is_transfer` = false、`is_recurring` = false、`is_owner_advance` = false、`created_by` = null(近期慣例)。

- **品名自動改寫**(zawa 慣用,不必再問;note 寫改寫後的名稱):`豆腐` → `好運通-豆腐`、`菇` → `好運通-菇`。
- 代墊列:`is_owner_advance` = true,`period_ym` = 購買日當月(不是撥還月),`spend_date` = 撥還日。撥還日一律購買日的次月 5 號,週末與國定假日不順延。依 §2 第 6 點算。欄位需已套用 `0054`。
- 年份:用台灣今天的年份;推出來的日期晚於今天時,問 zawa。
- 月手續費 note 用**全形**「（」「）」,例 `LINE Pay 手續費 11 月（HZ43850559 497 + HH41032292 261）`。
- **LINE Pay 收入只記賣價一筆**,不算也不寫手續費筆(手續費每月依發票記一筆)。
- **LINE Pay 月手續費**:輸入「LINE Pay 手續費 11 月 HZ43850559 497、HH41032292 261」。年份 = 不晚於台灣當月的最近一個 M 月(1 月貼「12 月」= 去年)。`spend_date` = 該月 5 號,`period_ym` = 該月,`amount` = 各發票含稅金額合計(列出 497 + 261 = 758 算式),`invoice_status` = received,`payment_method` = linepay,`direction` = out,類別 = 「手續費」(`expense_categories` 找啟用中的;找不到就自動建立,`direction` = out,不另外問)。
- 看不懂的項目(是收入還是支出、管道不明)列進問題,不要猜。

## 2. 查詢與計算(唯讀)

0. **hr 新鮮度檢查**(只在本次要算入帳日或撥還日時做,即下面第 4、6 步):算日期的程式與假日表讀本機 hr,本機落後遠端可能算錯。
   ```bash
   HR="$HOME/orca/projects/hr"
   DEPS="frontend/lib/bank-days.js frontend/lib/owner-advance.js frontend/lib/holidays.js frontend/lib/date-str.js frontend/lib/format.js"
   git -C "$HR" fetch --quiet origin main || echo "fetch 失敗"
   git -C "$HR" rev-list --count HEAD..origin/main
   git -C "$HR" diff --name-only HEAD origin/main -- $DEPS
   ```
   落後筆數 > 0 且 diff 列出檔案:停下來告訴 zawa「hr 本機落後遠端,算日期的檔有更新,請先在 hr pull」,不繼續算。落後但 diff 為空:一句帶過、照常算。fetch 失敗(沒網路等):一句提醒 zawa,照常用本機檔案算,不擋流程。**不得在 hr 執行 pull / merge / reset / checkout**,hr 只讀。`DEPS` 是 `bank-days.js`、`owner-advance.js` 遞迴 import 的檔案,這兩支改 import 時要同步更新。

1. **重複檢查**:同店 `spend_date` = 該日的非 LINE Pay 筆,及 `sale_date` = 該日的筆。代墊列另以 `is_owner_advance` 且 `spend_date` = 撥還日、`period_ym` = 購買月、金額與說明相同比對。已存在就列出來問 zawa,不寫。
2. **手續費類別**(月手續費用):`select id from expense_categories where store_id=… and name='手續費' and is_active order by created_at limit 1`,不寫死 id。查無結果就在 §4 同一交易內建立,§3 明細註明「將新建類別『手續費』」。
3. **月手續費重複檢查**:同店 `payment_method='linepay'`、`direction='out'`、`period_ym` = 該月、`note like 'LINE Pay 手續費 M 月%'` 已存在就列出來問 zawa,不寫。
4. **入帳日**(交易日後第 2 個銀行營業日,跳過週末與國定假日):
   ```bash
   HR="$HOME/orca/projects/hr"
   node --input-type=module -e "import {linepaySettleDate} from '$HR/frontend/lib/bank-days.js'; console.log(linepaySettleDate('2026-12-03'))"
   ```
5. **盤點日**:`account_balances` 最新 `as_of_date`;若記帳日期 ≤ 最新盤點日,提醒 zawa 這些流水不會算進帳戶推估值(§7 end-of-day 語意)。LINE Pay 月手續費的 `spend_date`(5 號)早於最新盤點日屬正常,盤點已含實際扣款,照寫並一句帶過,不當成問題。
6. **撥還日**(代墊列用,購買日的次月 5 號,不順延):
   ```bash
   HR="$HOME/orca/projects/hr"
   node --input-type=module -e "import {reimburseDateOf} from '$HR/frontend/lib/owner-advance.js'; console.log(reimburseDateOf('2026-12-03'))"
   ```

## 3. 列明細等確認

列表:`# / 入帳日 / 方向 / 金額 / 管道 / 說明 / 發票 / 代墊`,代墊列的入帳日即撥還日、「代墊」欄標「是」。附 LINE Pay 收入的入帳日;月手續費附「497 + 261 = 758」算式。有疑問的項目編號列在最後,每題附建議答案。**等 zawa 回 yes。**

## 4. 寫入(單一交易)

全部放同一個 `begin; … commit;`,任一筆失敗整批 rollback:

```sql
begin;
-- LINE Pay 收入:只寫一筆(入帳日已順延,sale_date = 交易日)
insert into ledger_entries (store_id, spend_date, sale_date, direction, amount, payment_method, period_ym, is_transfer, is_recurring)
values ('<store_id>', '<入帳日>', '<交易日>', 'in', <賣價>, 'linepay', '<YYYY-MM>', false, false);
-- LINE Pay 月手續費:一筆支出。先找或建「手續費」類別(同交易,已有啟用中的就不建)
insert into expense_categories (store_id, name, direction)
select '<store_id>', '手續費', 'out'
where not exists (select 1 from expense_categories where store_id='<store_id>' and name='手續費' and is_active);
insert into ledger_entries (store_id, spend_date, direction, amount, payment_method, category_id, note, invoice_status, period_ym, is_transfer, is_recurring)
values ('<store_id>', '<YYYY-MM>-05', 'out', <發票含稅合計>, 'linepay',
        (select id from expense_categories where store_id='<store_id>' and name='手續費' and is_active order by created_at limit 1),
        'LINE Pay 手續費 <M> 月（<發票號> <金額> + <發票號> <金額>）', 'received', '<YYYY-MM>', false, false);
-- 現金收入、一般支出:普通 insert。代墊:普通 insert,欄位 is_owner_advance = true、payment_method = 'bank'、spend_date = 撥還日、period_ym = 購買月。
commit;
```

## 5. 讀回核對與回報

讀回本次寫入的筆,逐欄對照明細;月手續費筆的 `category_id` 不可為 null。稽核筆數核對:寫入語句加 `returning id` 取得 id,再查 `select count(*) from audit_logs where entity = 'ledger_entries' and action = 'create' and entity_id in ('<id>', …);`,須等於寫入筆數。回報給 zawa:寫入幾筆、核對結果。寫錯不要自行刪除,先回報。

核對通過後執行 `scripts/backup-prod.sh`(唯讀匯出 prod、age 加密,覆蓋 `~/orca/projects/hr_db/dumps/hr-prod-latest.dump.age`),把輸出的摘要行(含超過 400 MB 的提醒)附在回報。失敗就回報錯誤訊息,不 rollback 已寫入的帳。

## 6. 查撥還金額(唯讀)

zawa 問「某日要匯多少給負責人」時用。撥還日沒指定就問 zawa 要哪一天(常見是 5 號)。結果與收支總匯「代墊撥還」卡同一份資料。用 §0 的連線方式執行:

```sql
-- 逐筆
select spend_date as 撥還日, period_ym as 歸屬月份, note as 說明, amount as 金額, invoice_status as 發票
from ledger_entries
where store_id = '<store_id>' and is_owner_advance and not is_transfer and spend_date = '<撥還日>'
order by period_ym, created_at;
-- 合計
select count(*) as 筆數, sum(amount) as 合計
from ledger_entries
where store_id = '<store_id>' and is_owner_advance and not is_transfer and spend_date = '<撥還日>';
```

回報逐筆與合計。只讀、不寫入。
