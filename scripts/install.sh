#!/usr/bin/env bash
# Install or update naukri-refresher on the Raspberry Pi. Safe to re-run (deploy.sh does).
#
#   sudo bash scripts/install.sh                  # Docker mode (default)
#   sudo bash scripts/install.sh --mode native    # Node + Chromium directly on the Pi
#   sudo bash scripts/install.sh --enable         # also enable + start the timer
#
# The mode is remembered in /etc/naukri-refresher/mode, so later re-runs keep it.
set -euo pipefail

APP_DIR=/opt/naukri-refresher
ETC_DIR=/etc/naukri-refresher
STATE_DIR=/var/lib/naukri-refresher
UNIT_DIR=/etc/systemd/system
SVC=naukri-refresher.service
TIMER=naukri-refresher.timer
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

MODE=""
ENABLE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:-}"; shift 2 ;;
    --enable) ENABLE=1; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
done
[ -z "$MODE" ] && [ -f "$ETC_DIR/mode" ] && MODE="$(cat "$ETC_DIR/mode")"
MODE="${MODE:-docker}"
[ "$MODE" = docker ] || [ "$MODE" = native ] || die "--mode must be docker or native"

[ "$(id -u)" -eq 0 ] || die "run with sudo"
arch="$(uname -m)"
[ "$arch" = aarch64 ] || die "64-bit OS required: uname -m says '$arch', expected 'aarch64'. Install 64-bit Raspberry Pi OS."
command -v systemd-creds >/dev/null || die "systemd-creds missing (need systemd >= 250)"
command -v python3 >/dev/null || die "python3 missing (used to read the schedule from config.json)"

info "mode: $MODE"

# --- user -------------------------------------------------------------------------------------
if ! id naukri >/dev/null 2>&1; then
  info "creating system user naukri (no login shell)"
  useradd --system --home-dir "$STATE_DIR" --no-create-home --shell /usr/sbin/nologin naukri
fi

# --- directories ------------------------------------------------------------------------------
install -d -m 0750 -o root -g naukri "$ETC_DIR" "$ETC_DIR/resume"
install -d -m 0700 -o root -g root "$ETC_DIR/creds"
install -d -m 0700 -o naukri -g naukri "$STATE_DIR" "$STATE_DIR/artifacts"
[ -f "$STATE_DIR/state.json" ] && chown naukri:naukri "$STATE_DIR/state.json" && chmod 0600 "$STATE_DIR/state.json"
echo "$MODE" >"$ETC_DIR/mode"

if [ ! -f "$ETC_DIR/config.json" ]; then
  install -m 0640 -o root -g naukri "$SRC_DIR/config.example.json" "$ETC_DIR/config.json"
  info "created $ETC_DIR/config.json from the example - EDIT IT before the first run"
else
  chown root:naukri "$ETC_DIR/config.json"; chmod 0640 "$ETC_DIR/config.json"
fi
find "$ETC_DIR/resume" -type f -exec chown root:naukri {} + -exec chmod 0640 {} +

# --- application files ------------------------------------------------------------------------
if [ "$SRC_DIR" != "$APP_DIR" ]; then
  info "copying app to $APP_DIR"
  install -d -m 0755 "$APP_DIR"
  # Keep previously installed node_modules / browsers (native mode) to avoid re-downloading.
  find "$APP_DIR" -mindepth 1 -maxdepth 1 ! -name node_modules ! -name ms-playwright -exec rm -rf {} +
  tar -C "$SRC_DIR" \
    --exclude=./.git --exclude=./node_modules --exclude=./dist --exclude=./ms-playwright \
    --exclude=./state.json --exclude=./artifacts --exclude=./resumes --exclude='./.env*' \
    -cf - . | tar -C "$APP_DIR" --no-same-owner -xf -
fi
chown -R root:root "$APP_DIR"
chmod -R u=rwX,go=rX "$APP_DIR"

# --- runtime ----------------------------------------------------------------------------------
if [ "$MODE" = docker ]; then
  command -v docker >/dev/null || die "Docker not installed. Install it (https://docs.docker.com/engine/install/debian/), then re-run."
  info "building image naukri-refresher:latest (pulls the arm64 Playwright base image)"
  docker build --pull -t naukri-refresher:latest "$APP_DIR"
  docker image prune -f >/dev/null || true
  install -m 0644 "$APP_DIR/systemd/naukri-refresher.service" "$UNIT_DIR/$SVC"
else
  command -v node >/dev/null || die "Node.js not installed. Install Node 22 LTS (NodeSource or nvm for root), then re-run."
  node_major="$(node -p 'process.versions.node.split(".")[0]')"
  [ "$node_major" -ge 20 ] || die "Node >= 20 required, found $(node -v)"
  info "installing npm dependencies and building"
  cd "$APP_DIR"
  npm ci --no-audit --no-fund
  npm run build
  info "installing Xvfb (virtual display for browserMode \"headed\")"
  apt-get install -y --no-install-recommends xvfb xauth >/dev/null
  info "installing Chromium (arm64) + system libraries"
  PLAYWRIGHT_BROWSERS_PATH="$APP_DIR/ms-playwright" npx playwright install --with-deps chromium \
    || die "Playwright could not install Chromium for this OS/arch; use --mode docker"
  npm prune --omit=dev --no-audit --no-fund
  chmod -R u=rwX,go=rX "$APP_DIR"
  install -m 0644 "$APP_DIR/systemd/naukri-refresher.native.service" "$UNIT_DIR/$SVC"
fi

# --- timer + schedule -------------------------------------------------------------------------
install -m 0644 "$APP_DIR/systemd/naukri-refresher.timer" "$UNIT_DIR/$TIMER"
schedule="$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("schedule","Mon..Fri 10:00"))
except Exception: print("Mon..Fri 10:00")' "$ETC_DIR/config.json")"
systemd-analyze calendar "$schedule" >/dev/null || die "invalid schedule '$schedule' in config.json (systemd OnCalendar syntax)"
install -d -m 0755 "$UNIT_DIR/$TIMER.d"
printf '[Timer]\nOnCalendar=\nOnCalendar=%s\n' "$schedule" >"$UNIT_DIR/$TIMER.d/schedule.conf"
info "schedule: $schedule"

# --- auto-apply (optional; Docker mode only) -------------------------------------------------
# Switched on by an "apply" section in config.json (mode "dry-run" or "auto"), off otherwise.
mapfile -t apply_cfg < <(python3 - "$ETC_DIR/config.json" <<'PY'
import json, sys
try:
    a = json.load(open(sys.argv[1])).get("apply")
except Exception:
    a = None
if not a or a.get("mode", "dry-run") == "off":
    print("off")
else:
    print(a.get("schedule", "Mon..Fri 11:00"))
    llm = a.get("llm")
    print((llm or {}).get("model", "qwen2.5:3b") if llm is not None else "")
PY
)
APPLY_TIMER=naukri-apply.timer
if [ "${apply_cfg[0]}" != off ]; then
  [ "$MODE" = docker ] || die "auto-apply (config \"apply\") is supported in Docker mode only"
  install -m 0644 "$APP_DIR/systemd/naukri-apply.service" "$UNIT_DIR/naukri-apply.service"
  install -m 0644 "$APP_DIR/systemd/naukri-apply.timer" "$UNIT_DIR/$APPLY_TIMER"
  systemd-analyze calendar "${apply_cfg[0]}" >/dev/null || die "invalid apply.schedule '${apply_cfg[0]}'"
  install -d -m 0755 "$UNIT_DIR/$APPLY_TIMER.d"
  printf '[Timer]\nOnCalendar=\nOnCalendar=%s\n' "${apply_cfg[0]}" >"$UNIT_DIR/$APPLY_TIMER.d/schedule.conf"
  info "auto-apply schedule: ${apply_cfg[0]}"
  [ -f "$ETC_DIR/answers.json" ] && { chown root:naukri "$ETC_DIR/answers.json"; chmod 0640 "$ETC_DIR/answers.json"; }
  if [ -n "${apply_cfg[1]:-}" ]; then
    install -m 0644 "$APP_DIR/systemd/naukri-ollama.service" "$UNIT_DIR/naukri-ollama.service"
    ollama_image="$(sed -n 's/^Environment=OLLAMA_IMAGE=//p' "$UNIT_DIR/naukri-ollama.service")"
    info "pulling $ollama_image"
    docker pull -q "$ollama_image" >/dev/null || die "could not pull $ollama_image"
    systemctl daemon-reload
    systemctl enable naukri-ollama.service >/dev/null 2>&1
    systemctl restart naukri-ollama.service
    info "waiting for the local model server"
    for _ in $(seq 1 60); do docker exec naukri-ollama ollama list >/dev/null 2>&1 && break; sleep 2; done
    info "downloading model ${apply_cfg[1]} (first time: ~2 GB)"
    docker exec naukri-ollama ollama pull "${apply_cfg[1]}" >/dev/null || die "could not pull model ${apply_cfg[1]}"
  fi
else
  for u in "$APPLY_TIMER" naukri-ollama.service; do
    systemctl disable --now "$u" >/dev/null 2>&1 || true
  done
fi

# --- daily summary (optional; Docker mode only) ---------------------------------------------
# Switched on by a "digest" section in config.json.
digest_schedule="$(python3 -c 'import json,sys
try: d = json.load(open(sys.argv[1])).get("digest")
except Exception: d = None
print(d.get("schedule", "Mon..Fri 12:00") if d else "off")' "$ETC_DIR/config.json")"
DIGEST_TIMER=naukri-digest.timer
if [ "$digest_schedule" != off ]; then
  [ "$MODE" = docker ] || die "the daily summary (config \"digest\") is supported in Docker mode only"
  install -m 0644 "$APP_DIR/systemd/naukri-digest.service" "$UNIT_DIR/naukri-digest.service"
  if [ "$digest_schedule" = after-apply ]; then
    # Triggered by the apply unit itself (OnSuccess=/OnFailure=), not by a timer.
    [ "${apply_cfg[0]}" != off ] || die 'digest.schedule "after-apply" needs an "apply" section'
    install -d -m 0755 "$UNIT_DIR/naukri-apply.service.d"
    printf '[Unit]
OnSuccess=naukri-digest.service
OnFailure=naukri-digest.service
' >"$UNIT_DIR/naukri-apply.service.d/digest.conf"
    rm -f "$UNIT_DIR/$DIGEST_TIMER" "$UNIT_DIR/$DIGEST_TIMER.d/schedule.conf"
    systemctl disable --now "$DIGEST_TIMER" >/dev/null 2>&1 || true
    info "summary: sent after every auto-apply run"
  else
    rm -f "$UNIT_DIR/naukri-apply.service.d/digest.conf"
    install -m 0644 "$APP_DIR/systemd/naukri-digest.timer" "$UNIT_DIR/$DIGEST_TIMER"
    systemd-analyze calendar "$digest_schedule" >/dev/null || die "invalid digest.schedule '$digest_schedule'"
    install -d -m 0755 "$UNIT_DIR/$DIGEST_TIMER.d"
    printf '[Timer]
OnCalendar=
OnCalendar=%s
' "$digest_schedule" >"$UNIT_DIR/$DIGEST_TIMER.d/schedule.conf"
    info "daily summary schedule: $digest_schedule"
  fi
else
  rm -f "$UNIT_DIR/naukri-apply.service.d/digest.conf"
  systemctl disable --now "$DIGEST_TIMER" >/dev/null 2>&1 || true
fi

# Regenerate the credentials drop-in from whatever *.cred files exist.
bash "$APP_DIR/scripts/set-credentials.sh" sync >/dev/null

# Calendar timers wait for time-sync.target; the Pi has no RTC, so make that target meaningful.
if systemctl list-unit-files systemd-time-wait-sync.service >/dev/null 2>&1; then
  systemctl enable systemd-time-wait-sync.service >/dev/null 2>&1 || true
fi

systemctl daemon-reload
if [ "$ENABLE" = 1 ]; then
  systemctl enable --now "$TIMER"
  info "timer enabled"
elif systemctl is-enabled --quiet "$TIMER" 2>/dev/null; then
  systemctl restart "$TIMER"
  info "timer restarted"
else
  info "timer NOT enabled yet. After a successful dry run: sudo systemctl enable --now $TIMER"
fi
if [ "${apply_cfg[0]}" != off ]; then
  # The config's "apply" section is the on-switch (mode "dry-run" applies to nothing).
  systemctl enable "$APPLY_TIMER" >/dev/null 2>&1
  systemctl restart "$APPLY_TIMER"
  info "auto-apply timer enabled"
fi

if [ "$digest_schedule" != off ] && [ "$digest_schedule" != after-apply ]; then
  systemctl enable "$DIGEST_TIMER" >/dev/null 2>&1
  systemctl restart "$DIGEST_TIMER"
  info "daily summary timer enabled"
fi

missing=()
[ -f "$ETC_DIR/creds/naukri-password.cred" ] || missing+=("credentials: sudo bash $APP_DIR/scripts/set-credentials.sh")
[ -f "$STATE_DIR/state.json" ] || missing+=("session: npm run manual-login on your laptop, then copy state.json (README)")
ls "$ETC_DIR/resume/"* >/dev/null 2>&1 || missing+=("resume: copy it into $ETC_DIR/resume/ and set resumePath")
if [ "${apply_cfg[0]}" != off ] && [ ! -f "$ETC_DIR/answers.json" ]; then
  missing+=("auto-apply answers: create $ETC_DIR/answers.json (see answers.example.json)")
fi
if [ "$digest_schedule" != off ]; then
  d_email="$(python3 -c 'import json,sys; print(1 if json.load(open(sys.argv[1]))["digest"].get("email") else 0)' "$ETC_DIR/config.json")"
  d_tg="$(python3 -c 'import json,sys; print(1 if json.load(open(sys.argv[1]))["digest"].get("telegram") else 0)' "$ETC_DIR/config.json")"
  if [ "$d_email" = 1 ] && [ ! -f "$ETC_DIR/creds/gmail-app-password.cred" ]; then
    missing+=("summary email: sudo bash $APP_DIR/scripts/set-credentials.sh gmail")
  fi
  if [ "$d_tg" = 1 ] && [ ! -f "$ETC_DIR/creds/telegram-bot-token.cred" ]; then
    missing+=("summary Telegram: sudo bash $APP_DIR/scripts/set-credentials.sh telegram")
  fi
fi
if [ ${#missing[@]} -gt 0 ]; then
  echo; echo "Still to do:"; printf '  - %s\n' "${missing[@]}"
fi
info "done"
