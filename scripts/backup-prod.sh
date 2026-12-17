#!/usr/bin/env bash
# backup-prod.sh — 唯讀匯出 prod → age 加密 → 覆蓋成單一檔案(本機每日備份)
#
# 由 /ledger、/delivery-payout 寫入並讀回核對成功後執行。不寫 DB、不落地明文。
# 參數同 hr scripts/backup.sh:pg_dump -Fc --no-owner --no-privileges(整個資料庫)。
#
# 環境變數(皆可選):
#   BACKUP_OUT             輸出檔,預設 $HOME/orca/projects/hr_db/dumps/hr-prod-latest.dump.age
#   BACKUP_AGE_RECIPIENT   age 公鑰,預設 zawa 現有公鑰(只用於加密)
#   BACKUP_AGE_IDENTITY    age 私鑰檔,預設 ~/proj/my/age.txt(只用於解密驗證)
#   BACKUP_WARN_MB         資料庫大小提醒門檻,預設 400(免費方案上限 500 MB 的 80%)
# 連線:從本 repo 根目錄的 .env.prod 載入 SUPABASE_DB_URL(不印值)。
#
# 用法:scripts/backup-prod.sh

set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${BACKUP_OUT:-$HOME/orca/projects/hr_db/dumps/hr-prod-latest.dump.age}"
RECIPIENT="${BACKUP_AGE_RECIPIENT:-age13fwl2zra5kx0gwg90nv44us8ft8c3y9pvfpqxw5h3px3srtlddtql7smqv}"
IDENTITY="${BACKUP_AGE_IDENTITY:-$HOME/proj/my/age.txt}"
WARN_MB="${BACKUP_WARN_MB:-400}"

mask() { sed -E 's#://[^@]*@#://***@#g'; }
fail() { echo "✋ 備份失敗:$1" >&2; exit 1; }

case "$WARN_MB" in ''|*[!0-9]*) fail "BACKUP_WARN_MB 必須是整數" ;; esac
for bin in pg_dump pg_restore psql age; do
  command -v "$bin" >/dev/null 2>&1 || fail "找不到指令 $bin"
done
[ -f "$ROOT/.env.prod" ] || fail "找不到 $ROOT/.env.prod"
[ -r "$IDENTITY" ] || fail "找不到 age 私鑰(無法驗證備份,不存未驗證的檔)"

set -a; . "$ROOT/.env.prod"; set +a
[ -n "${SUPABASE_DB_URL:-}" ] || fail ".env.prod 沒有設定 SUPABASE_DB_URL"

OUT_DIR="$(dirname "$OUT")"
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"
TMP="$(mktemp "$OUT.tmp.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

# 1. 連線與資料庫大小(唯讀)
DB_BYTES="$(psql "$SUPABASE_DB_URL" -Atqc 'select pg_database_size(current_database())' 2> >(mask >&2))" \
  || fail "連不上資料庫或查詢大小失敗"

# 2. 匯出並直接加密(明文只在 pipe 內)
set +e
pg_dump "$SUPABASE_DB_URL" --no-owner --no-privileges -Fc 2> >(mask >&2) \
  | age -r "$RECIPIENT" -o "$TMP"
ST=("${PIPESTATUS[@]}")
set -e
# age 先失敗時 pg_dump 會收到 SIGPIPE,所以先看 age
[ "${ST[1]}" -eq 0 ] || fail "age 加密失敗(檢查 BACKUP_AGE_RECIPIENT)"
[ "${ST[0]}" -eq 0 ] || fail "pg_dump 失敗"

# 3. 解密驗證:整份解得開(age 完整性檢查),且 pg_restore 讀得出來、含 ledger_entries
age -d -i "$IDENTITY" "$TMP" >/dev/null 2>&1 || fail "解密驗證失敗(age 解密)"
# pg_restore --list 只讀目錄就結束,age 可能收到 SIGPIPE(141),所以分開看各段狀態
set +e
LIST="$(age -d -i "$IDENTITY" "$TMP" 2>/dev/null | pg_restore --list 2> >(mask >&2); exit "${PIPESTATUS[1]}")"
LIST_RC=$?
set -e
[ "$LIST_RC" -eq 0 ] || fail "解密驗證失敗(pg_restore --list 讀不出來)"
grep -qE 'TABLE public ledger_entries ' <<<"$LIST" \
  || fail "驗證失敗:備份內找不到 public.ledger_entries"
TABLES="$(grep -cE '^[0-9]+; [0-9]+ [0-9]+ TABLE public ' <<<"$LIST" || true)"

# 4. 通過才原子覆蓋
chmod 600 "$TMP"
mv -f "$TMP" "$OUT"

FILE_SIZE="$(numfmt --to=iec --suffix=B "$(stat -c %s "$OUT")")"
DB_MB=$(( DB_BYTES / 1048576 ))
echo "✅ 備份完成:$OUT | 檔案 $FILE_SIZE | 備份內 public 表 $TABLES 張 | 資料庫 ${DB_MB} MB"
if [ "$DB_MB" -ge "$WARN_MB" ]; then
  echo "⚠ 資料庫 ${DB_MB} MB,已超過免費方案上限 500 MB 的 80%(門檻 ${WARN_MB} MB),請留意資料量。"
fi
