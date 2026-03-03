#!/bin/bash
# ╔══════════════════════════════════════════════════════════════════╗
# ║       XPanel Free Bot — Автоустановщик                         ║
# ║       Использование: sudo bash install-freebot.sh              ║
# ╚══════════════════════════════════════════════════════════════════╝

set -euo pipefail

R='\033[91m'; G='\033[92m'; Y='\033[93m'
C='\033[96m'; B='\033[1m';  N='\033[0m'

ok()    { echo -e "${G}  ✓  $*${N}"; }
err()   { echo -e "${R}  ✗  $*${N}"; exit 1; }
info()  { echo -e "${C}  ›  $*${N}"; }
warn()  { echo -e "${Y}  ⚠  $*${N}"; }
hdr()   { echo -e "\n${B}${C}  ━━━  $*  ━━━${N}"; }
ask()   { echo -e "${Y}  ?  $*${N}"; }
blank() { echo; }

[[ $EUID -ne 0 ]] && err "Запусти от root: sudo bash install-freebot.sh"
[[ ! -f /opt/xpanel/xpanel.db ]] && err "XPanel не установлен! Сначала запусти auto-install-full.sh"

clear
echo -e "${C}${B}"
cat << 'BANNER'

  ╔═══════════════════════════════════════════════════════════╗
  ║                                                           ║
  ║         XPanel Free Bot — Автоустановщик                 ║
  ║         Бесплатные подписки · 2 ГБ/месяц                 ║
  ║                                                           ║
  ╚═══════════════════════════════════════════════════════════╝

BANNER
echo -e "${N}"

# ────── Параметры ─────────────────────────────────────────────────
hdr "Конфигурация"
blank

ask "Токен Telegram бота (от @BotFather):"
read -rp "  → Токен: " TG_TOKEN
[[ -z "$TG_TOKEN" ]] && err "Токен не может быть пустым"

ask "Лимит трафика в ГБ на месяц (Enter = 2):"
read -rp "  → ГБ [2]: " FREE_GB
FREE_GB="${FREE_GB:-2}"

blank
echo -e "${B}  Параметры:${N}"
echo -e "  Токен:   ${TG_TOKEN:0:10}…"
echo -e "  Лимит:   ${FREE_GB} ГБ/месяц"
blank
read -rp "  Продолжить? [Y/n]: " CONFIRM
[[ "${CONFIRM,,}" == "n" ]] && { warn "Отменено"; exit 0; }

# ────── 1. Зависимости ────────────────────────────────────────────
hdr "Шаг 1/3 — Зависимости"
pip3 install pyTelegramBotAPI --break-system-packages -q 2>/dev/null && ok "pyTelegramBotAPI установлен" || warn "Возможно уже установлен"

# ────── 2. Файл бота ──────────────────────────────────────────────
hdr "Шаг 2/3 — Установка бота"

cat > /opt/xpanel/freebot.py << BOTPY
#!/usr/bin/env python3
"""XPanel Free Bot — бесплатные VPN подписки 2 ГБ/месяц"""

import telebot, sqlite3, secrets, uuid, base64, subprocess
from telebot.types import InlineKeyboardMarkup, InlineKeyboardButton
from datetime import datetime, timedelta
from pathlib import Path

TOKEN     = "$TG_TOKEN"
FREE_GB   = $FREE_GB
XPANEL_DB = "/opt/xpanel/xpanel.db"
BOT_DB    = "/opt/xpanel/freebot.db"
SUB_DIR   = Path("/opt/xpanel/subscriptions")

bot = telebot.TeleBot(TOKEN)

def init_bot_db():
    conn = sqlite3.connect(BOT_DB)
    conn.executescript("""
    CREATE TABLE IF NOT EXISTS free_users (
        tg_id      INTEGER PRIMARY KEY,
        tg_name    TEXT,
        username   TEXT UNIQUE,
        token      TEXT UNIQUE,
        user_uuid  TEXT UNIQUE,
        created_at TEXT,
        reset_at   TEXT,
        active     INTEGER DEFAULT 1
    );
    """)
    conn.commit()
    conn.close()

def get_bot_db():
    conn = sqlite3.connect(BOT_DB)
    conn.row_factory = sqlite3.Row
    return conn

def get_xpanel_db():
    conn = sqlite3.connect(XPANEL_DB)
    conn.row_factory = sqlite3.Row
    return conn

def gs(k, d=""):
    with get_xpanel_db() as db:
        r = db.execute("SELECT value FROM settings WHERE key=?", (k,)).fetchone()
        return r["value"] if r else d

def rebuild_xray():
    try:
        subprocess.run(["python3", "/opt/xpanel/xpanel.py", "rebuild"],
                       capture_output=True, timeout=10)
    except: pass

def gen_sub_file(token, user_uuid):
    domain   = gs("domain", "example.com")
    location = gs("vpn_location", "🇳🇱 Нидерланды")
    link     = (f"vless://{user_uuid}@{domain}:8080"
                f"?type=ws&security=none&host={domain}&path=%2Fupload#{location}")
    content  = base64.b64encode(link.encode()).decode()
    SUB_DIR.mkdir(parents=True, exist_ok=True)
    (SUB_DIR / f"{token}.txt").write_text(content)

def get_or_create_user(tg_id, tg_name):
    check_reset(tg_id)
    with get_bot_db() as db:
        u = db.execute("SELECT * FROM free_users WHERE tg_id=?", (tg_id,)).fetchone()
        if u:
            return dict(u)

    username   = f"free_{tg_id}"
    user_token = secrets.token_hex(16)
    user_uuid  = str(uuid.uuid4())
    now        = datetime.now().isoformat()
    next_reset = (datetime.now().replace(day=1) + timedelta(days=32)).replace(day=1).isoformat()

    try:
        with get_xpanel_db() as db:
            db.execute(
                "INSERT INTO users(username,uuid,token,created_at,expire_at,traffic_gb,active) VALUES(?,?,?,?,?,?,?)",
                (username, user_uuid, user_token, now, None, FREE_GB, 1)
            )
    except sqlite3.IntegrityError:
        pass

    with get_bot_db() as db:
        db.execute(
            "INSERT OR IGNORE INTO free_users(tg_id,tg_name,username,token,user_uuid,created_at,reset_at) VALUES(?,?,?,?,?,?,?)",
            (tg_id, tg_name, username, user_token, user_uuid, now, next_reset)
        )

    rebuild_xray()
    gen_sub_file(user_token, user_uuid)

    with get_bot_db() as db:
        return dict(db.execute("SELECT * FROM free_users WHERE tg_id=?", (tg_id,)).fetchone())

def get_user(tg_id):
    with get_bot_db() as db:
        u = db.execute("SELECT * FROM free_users WHERE tg_id=?", (tg_id,)).fetchone()
        return dict(u) if u else None

def check_reset(tg_id):
    u = get_user(tg_id)
    if not u: return
    if datetime.now() >= datetime.fromisoformat(u["reset_at"]):
        next_reset = (datetime.now().replace(day=1) + timedelta(days=32)).replace(day=1).isoformat()
        with get_bot_db() as db:
            db.execute("UPDATE free_users SET reset_at=?, active=1 WHERE tg_id=?",
                       (next_reset, tg_id))
        with get_xpanel_db() as db:
            db.execute("UPDATE users SET used_bytes=0, active=1 WHERE username=?", (u["username"],))
        rebuild_xray()

def get_used_mb(username):
    with get_xpanel_db() as db:
        r = db.execute("SELECT used_bytes FROM users WHERE username=?", (username,)).fetchone()
    return (r["used_bytes"] // 1024 // 1024) if r else 0

def days_until_reset(reset_at):
    delta = datetime.fromisoformat(reset_at) - datetime.now()
    return max(0, delta.days)

def progress_bar(used_mb, total_mb):
    pct    = min(100, int(used_mb / total_mb * 100)) if total_mb > 0 else 0
    filled = int(pct / 10)
    bar    = "█" * filled + "░" * (10 - filled)
    return bar, pct

def main_kb():
    kb = InlineKeyboardMarkup(row_width=1)
    kb.add(
        InlineKeyboardButton("🔗 Моя подписка",     callback_data="my_sub"),
        InlineKeyboardButton("📊 Мой трафик",       callback_data="my_stats"),
        InlineKeyboardButton("📱 Как подключиться", callback_data="how_to"),
    )
    return kb

def welcome_text(tg_name):
    vpn_name = gs("vpn_name", "XPanel VPN")
    return (
        f"👋 Привет, *{tg_name}*\\!\n\n"
        f"🎁 Добро пожаловать в *{vpn_name}*\n\n"
        f"✅ Тебе доступно *{FREE_GB} ГБ бесплатно* каждый месяц\n"
        f"🔄 Трафик сбрасывается 1\\-го числа каждого месяца\n\n"
        f"Выбери действие:"
    )

@bot.message_handler(commands=["start"])
def start(msg):
    tg_id   = msg.from_user.id
    tg_name = msg.from_user.first_name or "Пользователь"
    get_or_create_user(tg_id, tg_name)
    bot.send_message(tg_id, welcome_text(tg_name),
                     parse_mode="MarkdownV2", reply_markup=main_kb())

@bot.callback_query_handler(func=lambda c: c.data == "my_sub")
def my_sub(c):
    tg_id   = c.from_user.id
    tg_name = c.from_user.first_name or "Пользователь"
    check_reset(tg_id)
    u = get_or_create_user(tg_id, tg_name)

    domain   = gs("domain", "example.com")
    sub_url  = f"https://{domain}/sub/{u['token']}.txt"
    used_mb  = get_used_mb(u["username"])
    total_mb = FREE_GB * 1024
    left_mb  = max(0, total_mb - used_mb)
    days     = days_until_reset(u["reset_at"])
    bar, pct = progress_bar(used_mb, total_mb)
    vpn_name = gs("vpn_name", "XPanel VPN")

    text = (
        f"🔗 *Подписка {vpn_name}*\n\n"
        f"`{sub_url}`\n\n"
        f"{bar} {pct}%\n"
        f"├ Использовано: *{used_mb} МБ*\n"
        f"├ Осталось: *{left_mb} МБ*\n"
        f"└ Сброс через: *{days} дн\\.*\n\n"
        f"👆 Скопируй ссылку и добавь в приложение"
    )
    kb = InlineKeyboardMarkup(row_width=1)
    kb.add(
        InlineKeyboardButton("📱 Как подключиться?", callback_data="how_to"),
        InlineKeyboardButton("🔙 Назад", callback_data="back"),
    )
    bot.answer_callback_query(c.id)
    bot.edit_message_text(text, tg_id, c.message.message_id,
                          parse_mode="MarkdownV2", reply_markup=kb)

@bot.callback_query_handler(func=lambda c: c.data == "my_stats")
def my_stats(c):
    tg_id = c.from_user.id
    check_reset(tg_id)
    u = get_user(tg_id)
    if not u:
        bot.answer_callback_query(c.id, "Сначала напиши /start"); return

    used_mb  = get_used_mb(u["username"])
    total_mb = FREE_GB * 1024
    left_mb  = max(0, total_mb - used_mb)
    days     = days_until_reset(u["reset_at"])
    bar, pct = progress_bar(used_mb, total_mb)

    if pct >= 100:   status = "🔴 Трафик исчерпан"
    elif pct >= 80:  status = "🟡 Заканчивается"
    else:            status = "🟢 Активна"

    text = (
        f"📊 *Статистика трафика*\n\n"
        f"Статус: {status}\n\n"
        f"{bar} {pct}%\n\n"
        f"├ Использовано:  *{used_mb} МБ* из {total_mb} МБ\n"
        f"├ Осталось:      *{left_mb} МБ*\n"
        f"└ Сброс через:   *{days} дн\\.*\n\n"
        f"🔄 Трафик сбрасывается 1\\-го числа автоматически"
    )
    kb = InlineKeyboardMarkup()
    kb.add(InlineKeyboardButton("🔙 Назад", callback_data="back"))
    bot.answer_callback_query(c.id)
    bot.edit_message_text(text, tg_id, c.message.message_id,
                          parse_mode="MarkdownV2", reply_markup=kb)

@bot.callback_query_handler(func=lambda c: c.data == "how_to")
def how_to(c):
    tg_id = c.from_user.id
    text = (
        "📱 *Как подключиться*\n\n"
        "1️⃣ Скачай приложение:\n"
        "• Android: *v2RayTun* или *Hiddify*\n"
        "• iOS: *Streisand* или *Hiddify*\n"
        "• Windows: *v2rayN*\n\n"
        "2️⃣ Открой раздел *Подписки*\n\n"
        "3️⃣ Нажми *Добавить* → *Из URL*\n\n"
        "4️⃣ Вставь ссылку из раздела *Моя подписка*\n\n"
        "5️⃣ Нажми *Обновить* и подключайся\\! 🚀"
    )
    kb = InlineKeyboardMarkup(row_width=1)
    kb.add(
        InlineKeyboardButton("🔗 Моя подписка", callback_data="my_sub"),
        InlineKeyboardButton("🔙 Назад",        callback_data="back"),
    )
    bot.answer_callback_query(c.id)
    bot.edit_message_text(text, tg_id, c.message.message_id,
                          parse_mode="MarkdownV2", reply_markup=kb)

@bot.callback_query_handler(func=lambda c: c.data == "back")
def back(c):
    tg_id   = c.from_user.id
    tg_name = c.from_user.first_name or "Пользователь"
    bot.answer_callback_query(c.id)
    bot.edit_message_text(welcome_text(tg_name), tg_id, c.message.message_id,
                          parse_mode="MarkdownV2", reply_markup=main_kb())

if __name__ == "__main__":
    init_bot_db()
    print("🤖 XPanel Free Bot запущен...")
    bot.infinity_polling()
BOTPY

chmod +x /opt/xpanel/freebot.py
ok "freebot.py установлен"

# ────── 3. Systemd сервис ─────────────────────────────────────────
hdr "Шаг 3/3 — Запуск сервиса"

cat > /etc/systemd/system/xpanel-freebot.service << 'EOF'
[Unit]
Description=XPanel Free Bot
After=network.target

[Service]
ExecStart=python3 /opt/xpanel/freebot.py
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable xpanel-freebot
systemctl restart xpanel-freebot
sleep 2

if [[ "$(systemctl is-active xpanel-freebot)" == "active" ]]; then
    ok "Free Bot запущен!"
else
    warn "Бот не запустился — проверь: journalctl -u xpanel-freebot -n 20"
fi

# ────── Итог ─────────────────────────────────────────────────────
blank
echo -e "${G}${B}"
cat << 'EOF'
  ╔═══════════════════════════════════════════════════════════╗
  ║        ✓  XPanel Free Bot установлен!                    ║
  ╚═══════════════════════════════════════════════════════════╝
EOF
echo -e "${N}"
echo -e "${B}  Управление:${N}"
echo -e "  ${C}systemctl status xpanel-freebot${N}   — статус"
echo -e "  ${C}systemctl restart xpanel-freebot${N}  — перезапуск"
echo -e "  ${C}journalctl -u xpanel-freebot -f${N}   — логи"
blank
echo -e "${Y}  ➜ Напиши боту /start чтобы проверить работу${N}"
blank
