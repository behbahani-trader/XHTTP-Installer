#!/usr/bin/env bash
# =============================================================
#  netlify-deploy.sh — Standalone Netlify XHTTP Relay Deployer
#  فقط یه edge function روی Netlify deploy می‌کنه و URL می‌ده
# =============================================================
set -euo pipefail

# ── رنگ‌ها ────────────────────────────────────────────────────
C_GREEN="\033[0;32m"; C_YELLOW="\033[1;33m"; C_RED="\033[0;31m"
C_CYAN="\033[0;36m";  C_WHITE="\033[1;37m";  C_GRAY="\033[0;90m"
C_RESET="\033[0m"

ok()   { echo -e "  ${C_GREEN}✔${C_RESET}  $*"; }
info() { echo -e "  ${C_CYAN}→${C_RESET}  $*"; }
warn() { echo -e "  ${C_YELLOW}⚠${C_RESET}  $*"; }
fail() { echo -e "  ${C_RED}✘${C_RESET}  $*"; }
step() { echo -e "\n${C_WHITE}▶ $*${C_RESET}"; }

# ── بررسی root ─────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
  fail "لطفاً با root اجرا کنید: sudo bash netlify-deploy.sh"
  exit 1
fi

# ── ─────────────────────────────────────────────────────────
step "مرحله 1 — دریافت اطلاعات"

echo ""
echo -e "  ${C_CYAN}[ Netlify Token ]${C_RESET}"
echo -e "  ${C_GRAY}از app.netlify.com → User settings → Personal access tokens بگیرید${C_RESET}"
NETLIFY_TOKEN=""
while [[ -z "${NETLIFY_TOKEN// }" ]]; do
  read -rsp "  Token: " NETLIFY_TOKEN; echo
  [[ -z "${NETLIFY_TOKEN// }" ]] && fail "اجباری است."
done

echo ""
echo -e "  ${C_CYAN}[ Netlify Site Name ]${C_RESET}"
RAND_NAME="relay-$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom 2>/dev/null | head -c 6 || echo "$(date +%s | tail -c 6)")"
read -rp "  نام سایت [Enter برای: ${RAND_NAME}]: " SITE_NAME
SITE_NAME="${SITE_NAME:-$RAND_NAME}"

echo ""
echo -e "  ${C_CYAN}[ آدرس سرور upstream ]${C_RESET}"
echo -e "  ${C_GRAY}مثال: https://yourdomain.com:443  یا  https://1.2.3.4:12345${C_RESET}"
TARGET_DOMAIN=""
while [[ -z "${TARGET_DOMAIN// }" ]]; do
  read -rp "  TARGET_DOMAIN: " TARGET_DOMAIN
  [[ -z "${TARGET_DOMAIN// }" ]] && fail "اجباری است."
done
TARGET_DOMAIN="${TARGET_DOMAIN%/}"

echo ""
ok "Token    : ${NETLIFY_TOKEN:0:6}…"
ok "Site     : ${SITE_NAME}"
ok "Upstream : ${TARGET_DOMAIN}"

# ── مرحله 2: نصب Netlify CLI ──────────────────────────────
step "مرحله 2 — بررسی / نصب Netlify CLI"

# بررسی Node.js
if ! command -v node &>/dev/null; then
  info "نصب Node.js LTS..."
  curl -fsSL https://deb.nodesource.com/setup_lts.x | bash - >/dev/null 2>&1
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs >/dev/null 2>&1
  ok "Node.js: $(node -v)"
else
  node_ver=$(node -v)
  # باید >= 20 باشه
  node_maj=$(echo "$node_ver" | grep -oP '\d+' | head -1)
  if (( node_maj < 20 )); then
    info "Node.js ${node_ver} قدیمیه — آپگرید به LTS..."
    curl -fsSL https://deb.nodesource.com/setup_lts.x | bash - >/dev/null 2>&1
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs >/dev/null 2>&1
    ok "Node.js آپگرید شد: $(node -v)"
  else
    ok "Node.js: ${node_ver}"
  fi
fi

# نصب netlify-cli
if command -v netlify &>/dev/null && netlify --version &>/dev/null 2>&1; then
  ok "Netlify CLI: $(netlify --version 2>/dev/null | head -1)"
else
  info "نصب Netlify CLI..."

  # swap اگه RAM کمه
  total_mem=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 9999)
  swap_mb=$(awk '/SwapTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 9999)
  if (( total_mem < 2048 && swap_mb < 512 )); then
    info "RAM کمه (${total_mem}MB) — اضافه کردن swap موقت..."
    [[ ! -f /swapfile ]] && {
      fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 2>/dev/null
      chmod 600 /swapfile; mkswap /swapfile >/dev/null 2>&1; swapon /swapfile 2>/dev/null
    } || swapon /swapfile 2>/dev/null || true
  fi

  NPM_FLAGS="--no-audit --no-fund --no-progress --prefer-online --fetch-retries=5 --maxsockets=3"
  netlify_ok=false

  npm install -g netlify-cli $NPM_FLAGS >/dev/null 2>&1 \
    && command -v netlify &>/dev/null && netlify_ok=true

  if [[ "$netlify_ok" != "true" ]]; then
    warn "تلاش دوم با تنظیمات کم‌حافظه..."
    NODE_OPTIONS='--max-old-space-size=384' \
      npm install -g netlify-cli $NPM_FLAGS >/dev/null 2>&1 \
      && command -v netlify &>/dev/null && netlify_ok=true
  fi

  if [[ "$netlify_ok" != "true" ]]; then
    warn "نصب CLI ناموفق — ایجاد wrapper با npx..."
    cat > /usr/local/bin/netlify <<'NPXWRAP'
#!/usr/bin/env bash
exec env NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=384}" \
  npm_config_registry="https://registry.npmjs.org/" \
  npm_config_cache="/tmp/xhttp-npm-cache" \
  npx --yes --package netlify-cli netlify "$@"
NPXWRAP
    chmod +x /usr/local/bin/netlify
    NODE_OPTIONS='--max-old-space-size=384' netlify --version &>/dev/null 2>&1 && netlify_ok=true || true
  fi

  if [[ "$netlify_ok" == "true" ]]; then
    ok "Netlify CLI آماده: $(netlify --version 2>/dev/null | head -1)"
  else
    fail "نصب Netlify CLI ناموفق. دستی: npm install -g netlify-cli"
    exit 1
  fi
fi

export NETLIFY_AUTH_TOKEN="$NETLIFY_TOKEN"

# ── مرحله 3: احراز هویت ──────────────────────────────────
step "مرحله 3 — تأیید token"

whoami_out=$(NETLIFY_AUTH_TOKEN="$NETLIFY_TOKEN" netlify api getCurrentUser 2>&1 || true)
if ! echo "$whoami_out" | grep -qiE '"id":|"email":'; then
  fail "Token نامعتبر است."
  echo "  از https://app.netlify.com/user/applications#personal-access-tokens بگیرید"
  exit 1
fi
nl_email=$(echo "$whoami_out" | grep -oP '"email"\s*:\s*"\K[^"]+' || echo "ok")
ok "احراز هویت: ${nl_email}"

# ── مرحله 4: ساخت / پیدا کردن site ──────────────────────
step "مرحله 4 — ساخت سایت Netlify"

site_id=$(netlify api listSites 2>/dev/null | \
  grep -oP '"id"\s*:\s*"\K[^"]+(?=.*"name"\s*:\s*"'"${SITE_NAME}"'")' | head -1 || true)

if [[ -z "$site_id" ]]; then
  create_out=$(netlify api createSite --data "{\"name\":\"${SITE_NAME}\"}" 2>/dev/null || true)
  site_id=$(echo "$create_out" | grep -oP '"id"\s*:\s*"\K[^"]+' | head -1 || true)
  [[ -z "$site_id" ]] && { fail "ساخت سایت ناموفق"; exit 1; }
  ok "سایت جدید: ${SITE_NAME}  (id: ${site_id})"
else
  ok "سایت موجود: ${SITE_NAME}  (id: ${site_id})"
fi

# ── مرحله 5: ست کردن TARGET_DOMAIN ──────────────────────
step "مرحله 5 — تنظیم env var"

sleep 3

# پیدا کردن account_slug
ACCOUNT_SLUG=$(curl -sS --max-time 15 \
  "https://api.netlify.com/api/v1/sites/${site_id}" \
  -H "Authorization: Bearer ${NETLIFY_TOKEN}" 2>/dev/null | \
  grep -oP '"account_slug"\s*:\s*"\K[^"]+' | head -1 || true)
[[ -z "$ACCOUNT_SLUG" ]] && \
  ACCOUNT_SLUG=$(curl -sS --max-time 15 \
    "https://api.netlify.com/api/v1/accounts" \
    -H "Authorization: Bearer ${NETLIFY_TOKEN}" 2>/dev/null | \
    grep -oP '"slug"\s*:\s*"\K[^"]+' | head -1 || true)

info "account_slug: ${ACCOUNT_SLUG:-<نامشخص>}"

# تابع ست‌کردن env var از طریق REST API
_set_env() {
  local key="$1" value="$2"
  local api_base="https://api.netlify.com/api/v1/accounts/${ACCOUNT_SLUG}/env"
  [[ -z "$ACCOUNT_SLUG" ]] && { warn "account_slug نداریم"; return 1; }

  # حذف مقدار قبلی
  curl -sS --max-time 15 -o /dev/null \
    -X DELETE "${api_base}/${key}?site_id=${site_id}" \
    -H "Authorization: Bearer ${NETLIFY_TOKEN}" 2>/dev/null || true

  # تلاش با scope (پلن پولی)
  local body
  body=$(printf '[{"key":"%s","values":[{"value":"%s","context":"production"}],"scopes":["functions"]}]' "$key" "$value")
  local out
  out=$(curl -sS --max-time 20 \
    -X POST "${api_base}?site_id=${site_id}" \
    -H "Authorization: Bearer ${NETLIFY_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$body" 2>&1 || true)
  echo "$out" | grep -qE "\"key\"\s*:\s*\"${key}\"" && { ok "  ${key} ست شد (با scope)"; return 0; }

  # تلاش بدون scope (پلن رایگان)
  body=$(printf '[{"key":"%s","values":[{"value":"%s","context":"production"}]}]' "$key" "$value")
  out=$(curl -sS --max-time 20 \
    -X POST "${api_base}?site_id=${site_id}" \
    -H "Authorization: Bearer ${NETLIFY_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$body" 2>&1 || true)
  echo "$out" | grep -qE "\"key\"\s*:\s*\"${key}\"" && { ok "  ${key} ست شد (بدون scope)"; return 0; }

  # تلاش با context=all
  body=$(printf '[{"key":"%s","values":[{"value":"%s","context":"all"}]}]' "$key" "$value")
  out=$(curl -sS --max-time 20 \
    -X POST "${api_base}?site_id=${site_id}" \
    -H "Authorization: Bearer ${NETLIFY_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$body" 2>&1 || true)
  echo "$out" | grep -qE "\"key\"\s*:\s*\"${key}\"" && { ok "  ${key} ست شد (context=all)"; return 0; }

  warn "  REST API برای ${key} ناموفق. آخرین جواب: $(echo "$out" | head -c 200)"
  return 1
}

_set_env TARGET_DOMAIN "$TARGET_DOMAIN"

# ── مرحله 6: ساخت فایل‌های edge function ────────────────
step "مرحله 6 — آماده‌سازی فایل‌های deploy"

DEPLOY_DIR=$(mktemp -d)
mkdir -p "${DEPLOY_DIR}/netlify/edge-functions"
mkdir -p "${DEPLOY_DIR}/public"

# netlify.toml
cat > "${DEPLOY_DIR}/netlify.toml" <<'TOML'
[build]
  command = "echo 'No build step required'"
  publish = "public"

[[edge_functions]]
  function = "relay"
  path = "/*"
TOML

# public/index.html
cat > "${DEPLOY_DIR}/public/index.html" <<'HTML'
<!doctype html>
<html lang="en">
  <head><meta charset="utf-8"><title>Netlify Relay</title></head>
  <body><h1>Netlify Relay</h1><p>Edge Function is active on <code>/*</code>.</p></body>
</html>
HTML

# edge function: relay.js
cat > "${DEPLOY_DIR}/netlify/edge-functions/relay.js" <<'JS'
export const config = { path: "/*" };

const TARGET_BASE = (Netlify.env.get("TARGET_DOMAIN") || "").replace(/\/$/, "");

const STRIP_HEADERS = new Set([
  "host","connection","keep-alive","proxy-authenticate","proxy-authorization",
  "te","trailer","transfer-encoding","upgrade",
  "forwarded","x-forwarded-host","x-forwarded-proto","x-forwarded-port",
]);

export default async function handler(request) {
  if (!TARGET_BASE) {
    return new Response("Misconfigured: TARGET_DOMAIN is not set", { status: 500 });
  }
  try {
    const url = new URL(request.url);
    const targetUrl = TARGET_BASE + url.pathname + url.search;
    const headers = new Headers();
    let clientIp = null;
    for (const [key, value] of request.headers) {
      const k = key.toLowerCase();
      if (STRIP_HEADERS.has(k)) continue;
      if (k.startsWith("x-nf-") || k.startsWith("x-netlify-")) continue;
      if (k === "x-real-ip") { clientIp = value; continue; }
      if (k === "x-forwarded-for") { if (!clientIp) clientIp = value; continue; }
      headers.set(k, value);
    }
    if (clientIp) headers.set("x-forwarded-for", clientIp);
    const method = request.method;
    const fetchOptions = { method, headers, redirect: "manual" };
    if (method !== "GET" && method !== "HEAD") fetchOptions.body = request.body;
    const upstream = await fetch(targetUrl, fetchOptions);
    const responseHeaders = new Headers();
    for (const [key, value] of upstream.headers) {
      if (key.toLowerCase() === "transfer-encoding") continue;
      responseHeaders.set(key, value);
    }
    return new Response(upstream.body, { status: upstream.status, headers: responseHeaders });
  } catch {
    return new Response("Bad Gateway: Relay Failed", { status: 502 });
  }
}
JS

ok "فایل‌های edge function آماده شد"

# ── مرحله 7: deploy ──────────────────────────────────────
step "مرحله 7 — Deploy به Netlify"

NETLIFY_URL=""
deploy_log=$(mktemp)

pushd "$DEPLOY_DIR" >/dev/null
netlify deploy --prod \
  --dir public \
  --site "$site_id" 2>&1 | tee "$deploy_log" || true
popd >/dev/null

deploy_out=$(cat "$deploy_log")
rm -f "$deploy_log"

# بررسی موفقیت CLI
cli_url=$(echo "$deploy_out" | grep -oP 'https://[a-z0-9-]+\.netlify\.app' | grep -v -- '--' | head -1 || true)
cli_failed=false
echo "$deploy_out" | grep -qiE "JSONHTTPError|Forbidden|Unauthorized|Error: .* 40[13]|deploy.*failed|access denied" && cli_failed=true
[[ -z "$cli_url" ]] && cli_failed=true

if [[ "$cli_failed" == "true" ]]; then
  warn "Netlify CLI deploy ناموفق — fallback به REST API zip upload..."

  # نصب zip اگه نیست
  command -v zip &>/dev/null || {
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq zip 2>/dev/null || true
  }
  command -v zip &>/dev/null || { fail "zip نصب نشد — fallback ناموفق"; exit 1; }

  tmp_zip=$(mktemp --suffix=.zip)
  pushd "$DEPLOY_DIR" >/dev/null
  zip -rq "$tmp_zip" netlify.toml public netlify 2>&1 | tail -3
  popd >/dev/null

  info "آپلود zip ($(du -h "$tmp_zip" | awk '{print $1}'))..."
  upload_resp=$(curl -s --max-time 90 -w "\n%{http_code}" \
    -X POST "https://api.netlify.com/api/v1/sites/${site_id}/deploys" \
    -H "Authorization: Bearer ${NETLIFY_TOKEN}" \
    -H "Content-Type: application/zip" \
    --data-binary "@${tmp_zip}" 2>&1 || true)
  rm -f "$tmp_zip"

  upload_code=$(echo "$upload_resp" | tail -1)
  upload_body=$(echo "$upload_resp" | sed '$d')

  if [[ "$upload_code" == "200" || "$upload_code" == "201" ]]; then
    NETLIFY_URL=$(echo "$upload_body" | grep -oP '"deploy_ssl_url"\s*:\s*"\K[^"]+' | head -1 || true)
    [[ -z "$NETLIFY_URL" ]] && NETLIFY_URL=$(echo "$upload_body" | grep -oP '"ssl_url"\s*:\s*"\K[^"]+' | head -1 || true)
    [[ -z "$NETLIFY_URL" ]] && NETLIFY_URL=$(echo "$upload_body" | grep -oP '"url"\s*:\s*"\K[^"]+' | head -1 || true)
    if [[ -n "$NETLIFY_URL" ]]; then
      ok "REST API deploy موفق: ${NETLIFY_URL}"
    else
      warn "Deploy موفق بود ولی URL پارس نشد — داشبورد Netlify را چک کنید"
      echo "$upload_body" | head -c 300
      exit 1
    fi
  else
    fail "REST API deploy هم ناموفق بود (HTTP ${upload_code})"
    echo "$upload_body" | head -c 400
    echo ""
    echo -e "  ${C_YELLOW}راه‌حل:${C_RESET}"
    echo "  1. به https://app.netlify.com/user/applications#personal-access-tokens بروید"
    echo "  2. یک token جدید بسازید (نه scoped — دکمه 'New access token' قدیمی)"
    echo "  3. دوباره اسکریپت را با token جدید اجرا کنید"
    rm -rf "$DEPLOY_DIR"
    exit 1
  fi
else
  NETLIFY_URL="$cli_url"
  ok "Deploy موفق: ${NETLIFY_URL}"
fi

# ── مرحله 8: تأیید edge function ─────────────────────────
step "مرحله 8 — تأیید edge function"

verify_ok=false
for attempt in 1 2 3; do
  info "بررسی (${attempt}/3) — صبر برای CDN..."
  sleep 5
  v_code=$(curl -sk -o /dev/null -w "%{http_code}" -X POST "${NETLIFY_URL}/" \
    --max-time 12 -d "ping" 2>/dev/null || echo "000")
  v_body=$(curl -sk -X POST "${NETLIFY_URL}/" --max-time 12 -d "ping" 2>&1 || true)

  if echo "$v_body" | grep -qi "Looks like you.*broken link\|Page not found"; then
    warn "  404 ایستا — edge function هنوز route نشده. redeploy..."
    pushd "$DEPLOY_DIR" >/dev/null
    netlify deploy --prod --dir public --skip-functions-cache \
      --site "$site_id" >/dev/null 2>&1 || true
    popd >/dev/null
  elif [[ "$v_code" == "500" ]] && echo "$v_body" | grep -qi "Misconfigured\|TARGET_DOMAIN"; then
    warn "  HTTP 500: TARGET_DOMAIN دیده نشد — re-apply + redeploy..."
    _set_env TARGET_DOMAIN "$TARGET_DOMAIN" || true
    sleep 2
    pushd "$DEPLOY_DIR" >/dev/null
    netlify deploy --prod --dir public --skip-functions-cache \
      --site "$site_id" >/dev/null 2>&1 || true
    popd >/dev/null
  else
    verify_ok=true
    ok "Edge function پاسخ داد (HTTP ${v_code})"
    break
  fi
done

[[ "$verify_ok" != "true" ]] && \
  warn "Edge function هنوز پاسخ نداد — ولی URL زیر معتبره. چند دقیقه صبر کنید."

# پاک‌سازی
rm -rf "$DEPLOY_DIR"

# ── نتیجه نهایی ──────────────────────────────────────────
echo ""
echo -e "${C_GREEN}╔══════════════════════════════════════════════════════╗${C_RESET}"
echo -e "${C_GREEN}║            Deploy موفق!                             ║${C_RESET}"
echo -e "${C_GREEN}╚══════════════════════════════════════════════════════╝${C_RESET}"
echo ""
echo -e "  ${C_WHITE}Netlify URL   :${C_RESET}  ${C_YELLOW}${NETLIFY_URL}${C_RESET}"
echo -e "  ${C_WHITE}Site Name     :${C_RESET}  ${SITE_NAME}"
echo -e "  ${C_WHITE}Site ID       :${C_RESET}  ${site_id}"
echo -e "  ${C_WHITE}Target Domain :${C_RESET}  ${TARGET_DOMAIN}"
echo ""
echo -e "  ${C_GRAY}داشبورد: https://app.netlify.com/projects/${SITE_NAME}${C_RESET}"
echo ""
