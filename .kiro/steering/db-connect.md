---
inclusion: auto
name: db-connect
description: How to connect to the prod Supabase Postgres for the hr DB-experiment repo. Use when running psql, SUPABASE_DB_URL, pooler, supabase link/db push, loading .env.prod, or any DB connection task.
---

# 連線方式(僅 prod)

本專案只有 prod(`vdvcysrbxxfonylodkrk`,ap-southeast-1),沒有 dev。憑證在 `.env.prod`(已授權、勿印值/勿提交)。唯讀 select 直接跑;寫入規則見 `db-safety.md`。

## psql(走 pooler)
```bash
set -a; . ./.env.prod; set +a    # 每次 shell 呼叫都重新載入;不印出值
psql "$SUPABASE_DB_URL" -c "select app_schema_version();"
```
- `.env.prod` 的 `SUPABASE_DB_URL` 本身即 pooler(`aws-0-ap-southeast-1.pooler.supabase.com`,user `postgres.<ref>`),直接用。
- 直連 host(`db.<ref>.supabase.co`)是 IPv6,本機連不到,不要用。

## Supabase CLI(migration 草案)
```bash
export SUPABASE_ACCESS_TOKEN="$(grep '^SUPABASE_ACCESS_TOKEN=' .env.prod | cut -d= -f2-)"
PW="$(grep '^SUPABASE_DB_PASSWORD=' .env.prod | cut -d= -f2-)"
supabase link --project-ref "$SUPABASE_PROJECT_REF" --password "$PW"   # 確認 ref = vdvcysrbxxfonylodkrk
```
> 每個 shell 獨立,CLI 指令都要重新 export token。

## 重載 PostgREST schema cache(新增/更名 表‧欄位‧函式後)
```bash
psql "$SUPABASE_DB_URL" -c "notify pgrst, 'reload schema';"   # 否則前端經 anon 報 PGRST205
```
