#!/usr/bin/env bash
# Sets up the daily summary on the Pi. Normally started by scripts/setup-digest.ps1 from a laptop:
#
#   bash scripts/setup-digest.sh <gmail-address> <telegram-chat-id>
#
# The Gmail App Password and Telegram bot token are asked for by set-credentials.sh with hidden
# input and stored as encrypted systemd credentials; they never appear in arguments or files.
set -euo pipefail
set +x

EMAIL="${1:?usage: setup-digest.sh <gmail-address> <telegram-chat-id>}"
CHAT="${2:?usage: setup-digest.sh <gmail-address> <telegram-chat-id>}"
APP_DIR=/opt/naukri-refresher
CONFIG=/etc/naukri-refresher/config.json

[[ "$EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || { echo "error: '$EMAIL' is not an email address" >&2; exit 64; }
[[ "$CHAT" =~ ^-?[0-9]+$ ]] || { echo "error: chat id must be a number (from @userinfobot)" >&2; exit 64; }

echo "==> sudo (your Pi password)"
sudo -v

echo
echo "==> Gmail App Password: 16 letters from https://myaccount.google.com/apppasswords (spaces are fine)"
sudo bash "$APP_DIR/scripts/set-credentials.sh" gmail

echo
echo "==> Telegram bot token from @BotFather (looks like 123456:ABC...)"
sudo bash "$APP_DIR/scripts/set-credentials.sh" telegram

echo
echo "==> updating the digest section of $CONFIG"
sudo cp "$CONFIG" "$CONFIG.bak-digest-setup"
sudo python3 - "$CONFIG" "$EMAIL" "$CHAT" <<'PY'
import json, os, sys
path, email, chat = sys.argv[1:4]
with open(path) as f:
    c = json.load(f)
d = c.setdefault("digest", {})
d.setdefault("schedule", "Mon..Fri 12:00")
d["email"] = {"from": email, "to": [email]}
d["telegram"] = {"chatId": chat}
st = os.stat(path)
with open(path + ".tmp", "w") as f:
    json.dump(c, f, indent=2)
os.chown(path + ".tmp", st.st_uid, st.st_gid)
os.chmod(path + ".tmp", st.st_mode)
os.replace(path + ".tmp", path)
print(f"digest: email {email}, telegram chat {chat}, schedule {d['schedule']}")
PY

# Installs/refreshes the digest timer and regenerates the credential drop-ins.
sudo bash "$APP_DIR/scripts/install.sh" | tail -4

echo
read -r -p "Send a test summary now? [Y/n] " ans
if [[ ! "$ans" =~ ^[Nn] ]]; then
  if sudo systemctl start naukri-digest.service; then
    echo "==> sent. Check your Gmail inbox (and spam) and Telegram."
  else
    echo "==> sending failed. Last log lines:"
    sudo journalctl -u naukri-digest.service -n 15 --no-pager -o cat
    exit 1
  fi
fi
