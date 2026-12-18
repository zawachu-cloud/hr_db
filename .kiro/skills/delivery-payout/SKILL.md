---
name: delivery-payout
description: 把 foodpanda / Uber Eats 對帳單(zip/PDF/xlsx 或貼上的對帳摘要)核對後寫進 prod 的 ledger_entries。當 zawa 給外送平台對帳檔、貼對帳摘要或說「記 foodpanda / Uber Eats 撥款」時使用;建議每次開新 session,用 code agent(sonnet)執行。用法:/delivery-payout <檔案路徑>。
---

# 外送平台撥款記帳(寫進 prod `ledger_entries`)

要記的對帳檔或摘要:$ARGUMENTS

> 資料模型見 `$HOME/orca/projects/hr/docs/daily-expenses.md` §7「外送平台撥款」,名詞見 `$HOME/orca/projects/hr/docs/glossary.md`(文件留在 hr,不複製)。本檔只寫操作步驟。
> 這是**正式帳**:一律先列明細等 zawa 回 yes 才寫入。

## 0. 連線與資安

連線方式、遮罩、heredoc 規則同 `/ledger` §0(本 repo `.kiro/skills/ledger/SKILL.md`;prod、`.env.prod`、不印連線字串)。在 hr_db 根目錄執行。另外:

- 對帳檔解壓到 `/tmp/<平台>_<日期>/`,不解壓進 repo,用完刪除(§7)。
- 顧客個資(姓名、電話、地址、備註)不寫進任何檔、note 或回報。
- PDF 用 `pdftotext -layout`。xlsx 用 `python3` + `openpyxl`(3.1.5,已安裝)。pandas 沒裝;`unzip` 可用。不得安裝新依賴。

### DB 會擋的錯

寫入的規則由資料庫強制(hr 的 0055,與 `/ledger` 相同),違規時整批 rollback,錯誤訊息含規則名。這裡最容易碰到:佣金或收費筆綁的收入不同店、綁的對象不是收入或是轉帳(`ledger_entries_linked_*`)、金額為負、收入帶發票狀態。遇到就回報 zawa,不改成別的組合硬塞。規則全文見 `$HOME/orca/projects/hr/docs/daily-expenses.md` §2「資料庫寫入規則(0055)」。稽核由觸發器自動寫入 `audit_logs`,skill 不手寫。

## 1. 對帳檔格式

### foodpanda

- zip 內一份 PDF 對帳單、一份 xlsx。
- xlsx「附件1」:逐筆訂單(單號小寫,如 `vf82-2647-xxxx`),含商品金額、商家促銷折扣、佣金、應付等欄。拒單不在此表。
- xlsx「附件2」:收費項目(欄位:項目、詳細資訊、金額、幣別)。詳細資訊如 `11/20_拒單費用_VF82-2647-8KXY`(單號大寫)。
- PDF 內容:結帳週期、商品金額合計、商家促銷折扣、交易金額小計、佣金(費率與基礎)、收費項目、商家應收(撥款)與撥款條款。
- PDF 可能提到「附件3(累計未結金額)」。實例 zip 沒有該檔,缺了不算錯誤。
- **撥款日一律以 PDF 條款為準**。實例:16 日到月底的週期於次月 10 號撥款。1–15 日週期的撥款日尚未確認:PDF 有寫就照寫,讀不到就問 zawa,不自己推。

### Uber Eats

zawa 貼對帳摘要文字,沒有檔案。欄位:

- 總銷售額 / 銷售額（N 訂單）
- 行銷、商品優惠
- Uber 服務費 / 平台服務費
- 修正內容 / 淨扣款金額（N 訂單）
- 調整
- 淨費用 = 銀行入款

撥款日以 zawa 給的銀行入款日為準。對帳單不列服務費率,note 不寫費率。

## 2. 核對(任一不符就列進問題、不寫入)

**Uber Eats**:銷售額 − 行銷 − 商品優惠 − 平台服務費 − 修正扣款 ± 調整 = 淨費用 = 銀行入款。以下 1–4 為 foodpanda。

1. PDF 交易小計 − 佣金 − 收費項目 = PDF 撥款。
2. 附件1 應付合計 − 附件2 合計 = PDF 撥款。
3. 附件1 佣金加總 = PDF 佣金。
4. 列出筆數、外送 / 自取筆數、收費項目明細(單號可列)。自取單也被抽佣時,附上該金額。

實例(2026-11 後半月,可當核對範例):商品 54,275 − 促銷 10,068 = 交易小計 44,343;佣金 28% = 12,380;拒單費 3 × 15 = 45;撥款 31,918(= 附件1 應付合計 31,963 − 收費 45)。
佣金基礎以 PDF 為準,不一定等於交易小計(實例基礎 44,207);44,207 × 28% = 12,378,逐筆四捨五入加總 12,380,差 2 元屬正常。核對以 PDF 金額為準;基礎與交易小計的差額列給 zawa 看。

## 3. 明細規則(zawa 已確認)

每期記 1 筆收入 + 1 筆佣金(Uber Eats 為平台服務費)+ 每種收費項目 1 筆(沒有收費就只記 2 筆)。

共同欄位:`store_id`(查 `stores`,多間店問 zawa)、`spend_date` = 撥款日(即使晚於今天)、`period_ym` = 結帳週期所屬月、`payment_method` = `foodpanda`(Uber Eats 為 `ubereats`)、`sale_date` / `payee` / `created_by` = null、`is_transfer` / `is_recurring` / `is_owner_advance` = false。

| 類型 | direction | amount | category | invoice_status | linked_entry_id | note 格式 |
|------|-----------|--------|----------|----------------|-----------------|-----------|
| 收入 | in | 交易金額小計(已扣促銷;促銷不另記) | null | null | null | `foodpanda 營收 MM/DD–MM/DD（N 筆）` |
| 佣金 | out | 對帳單佣金 | 「手續費」(查 id,不寫死) | pending | 收入筆 id | `foodpanda 佣金 28%（MM/DD–MM/DD）`(費率照對帳單) |
| 收費項目 | out | 該項金額 | 「手續費」 | pending | 收入筆 id | `foodpanda 拒單費 3 筆（11/20）`(項目名、筆數、日期;多個日期用「、」) |

note 一律以平台名開頭,括號與逗號用全形,日期區間用 en dash「–」。

Uber Eats 的明細:

| 類型 | amount | invoice_status | note 格式 |
|------|--------|----------------|-----------|
| 收入 | 銷售額扣行銷、商品優惠後(促銷不另記,同 foodpanda) | null | `Uber Eats 營收 MM/DD–MM/DD（N 筆）` |
| 平台服務費 | 對帳單平台服務費 | pending(有發票) | `Uber Eats 平台服務費（MM/DD–MM/DD）` |
| 修正扣款 | 修正內容淨扣款金額 | **none**(直接扣、無發票) | `Uber Eats 修正扣款 N 筆（MM/DD–MM/DD）` |

兩筆支出都是 `手續費` 類別、`linked_entry_id` 指向收入筆。沒有修正扣款就不記該筆。

金額一律記正數。佣金、收費與扣款都是支出,不記負數;與收入同店。

## 4. 查詢(唯讀)

```sql
-- 重複檢查:同店同管道,同週期字串、或同撥款日同金額(同月另一期也是同 period_ym,不用它判斷)
select id, spend_date, period_ym, direction, amount, note from ledger_entries
where store_id = '<store_id>' and payment_method = '<foodpanda|ubereats>'
  and (note like '%<MM/DD–MM/DD>%' or (spend_date = '<撥款日>' and amount = <收入金額>))
order by spend_date, created_at;
-- 手續費類別 id
select id from expense_categories where store_id = '<store_id>' and name = '手續費';
-- 最新盤點日
select max(as_of_date) from account_balances where store_id = '<store_id>';
```

重複就列出來問 zawa,不寫。撥款日 ≤ 最新盤點日時,提醒 zawa 這些流水不會算進帳戶推估值(同本 repo `/ledger` §2 第 5 點)。

## 5. 列明細等 yes

表格欄位:`# / 入帳日 / 方向 / 金額 / 管道 / 類別 / 說明 / 發票`。附核對結果與**銀行淨收(= 撥款)**。有疑問的項目編號列在最後,每題附建議答案。**等 zawa 回 yes。**

## 6. 寫入(單一交易)

全部放同一個 `begin; … commit;`,任一筆失敗整批 rollback。收入筆用 CTE 取得 id,佣金與收費項目在同一條語句綁定:

```sql
begin;
with s as (select '<store_id>'::uuid sid),
     fee as (select id from expense_categories where store_id = (select sid from s) and name = '手續費'),
     inc as (
       insert into ledger_entries (store_id, spend_date, direction, amount, payment_method, note, period_ym, sale_date, payee, created_by, is_transfer, is_recurring, is_owner_advance)
       values ((select sid from s), '<撥款日>', 'in', <交易小計>, 'foodpanda', 'foodpanda 營收 <MM/DD–MM/DD>（<N> 筆）', '<YYYY-MM>', null, null, null, false, false, false)
       returning id)
insert into ledger_entries (store_id, spend_date, direction, amount, payment_method, category_id, note, invoice_status, linked_entry_id, period_ym, sale_date, payee, created_by, is_transfer, is_recurring, is_owner_advance)
select (select sid from s), '<撥款日>', 'out', x.amt, 'foodpanda', (select id from fee), x.note, x.inv, (select id from inc), '<YYYY-MM>', null, null, null, false, false, false
from (values
  (<佣金>, 'foodpanda 佣金 28%（<MM/DD–MM/DD>）', 'pending'),
  (<收費金額>, 'foodpanda 拒單費 <N> 筆（<MM/DD>）', 'pending')
) as x(amt, note, inv);
commit;
```

收費項目沒有就刪掉 `values` 內那一列。多種收費就多列。Uber Eats 把 `foodpanda` 換成 `ubereats`,`values` 放平台服務費(`pending`)與修正扣款(`none`)。

## 7. 讀回核對與回報

```sql
select id, spend_date, direction, amount, payment_method, category_id, note, invoice_status, linked_entry_id, period_ym
from ledger_entries
where store_id = '<store_id>' and payment_method = '<pm>' and spend_date = '<撥款日>' and note like '<平台名> %'
order by created_at;
-- 稽核筆數:entity_id 放上面讀回的 id,結果須等於寫入筆數(2 或 3)
select count(*) from audit_logs where entity = 'ledger_entries' and action = 'create' and entity_id in ('<id>', …);
```

- 逐欄對照 §5 明細。
- 佣金與收費筆的 `linked_entry_id` 都指向收入筆。
- 收入 − 佣金 − 收費項目 = 撥款。
- 寫錯不自行刪除,先回報 zawa。
- 核對通過後執行 `scripts/backup-prod.sh`(唯讀匯出 prod、age 加密,覆蓋 `~/orca/projects/hr_db/dumps/hr-prod-latest.dump.age`),把輸出的摘要行(含超過 400 MB 的提醒)附在回報。失敗就回報錯誤訊息,不 rollback 已寫入的帳。
- 回報寫入幾筆、核對結果、銀行淨收、備份摘要行。
- 刪除 `/tmp/<平台>_<日期>/`。

## 8. Uber Eats 實例

2026-12,12/04–12/06,6 單:銷售額 2,020 − 平台服務費 304 − 修正扣款 57（1 單）= 淨費用 1,659,12/10 入款。寫入 3 筆:收入 2,020、平台服務費 304(pending)、修正扣款 57(none),`spend_date` = 2026-12-10,`period_ym` = 2026-12。
