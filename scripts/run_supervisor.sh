#!/usr/bin/env bash
# 24/7 Horizon Server Supervisor — Hardened for Public GitHub Repo (Unlimited Actions Minutes).
# Manages: Horizon install -> MC 26.3 prepare/cache -> world restore -> playit.gg tunnel ->
#          15m encrypted live checkpoints -> graceful 350m node handover -> zero public log leaks.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SERVER_DIR="${SERVER_DIR:-$REPO_ROOT/server-data}"
HORIZON_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/horizon"
MAX_RUNTIME_MINUTES="${MAX_RUNTIME_MINUTES:-350}"
BACKUP_INTERVAL_MINUTES="${BACKUP_INTERVAL_MINUTES:-15}"
INTERACTIVE="${1:-}"

# Mutable server files + logs kept inside AES-256 encrypted Release archive (never printed to public stdout)
STATE_ITEMS=(
  server.toml
  server.properties
  eula.txt
  world
  dimensions
  ops.json
  whitelist.json
  whitelist-bypass.txt
  banned-players.json
  banned-ips.json
  usercache.json
  managed-players.json
  config
  horizon-mod-data
  logs
)

PLAYIT_PID=""
SHUTTING_DOWN=0

log() { echo "[$(date -u +'%Y-%m-%dT%H:%M:%SZ')] [supervisor] $*"; }

can_sync_state() {
  [[ -n "${STATE_PASSPHRASE:-}" && -n "${GH_TOKEN:-}" ]]
}

save_world_state() {
  if ! can_sync_state; then
    log "STATE_PASSPHRASE or GH_TOKEN unset; skipping remote state upload."
    return 0
  fi
  bash "$REPO_ROOT/scripts/state_sync.sh" upload "world-latest" "$SERVER_DIR" "${STATE_ITEMS[@]}"
}

graceful_shutdown() {
  if [[ "$SHUTTING_DOWN" -eq 1 ]]; then
    return
  fi
  SHUTTING_DOWN=1
  log "Signal received — stopping Horizon cleanly and persisting encrypted world state..."
  if command -v horizon-server >/dev/null 2>&1 && [[ -f "$SERVER_DIR/server.toml" ]]; then
    horizon-server --dir "$SERVER_DIR" cmd say "[Server] Dang luu world va tam dung node..." >/dev/null 2>&1 || true
    horizon-server --dir "$SERVER_DIR" stop || true
  fi
  save_world_state || log "WARNING: Final state upload encountered an error."
  if [[ -n "$PLAYIT_PID" ]] && kill -0 "$PLAYIT_PID" 2>/dev/null; then
    kill "$PLAYIT_PID" 2>/dev/null || true
  fi
  log "Shutdown complete."
}

trap graceful_shutdown EXIT INT TERM

# 1. Install Horizon (signed Ed25519 verification via OpenSSL 3)
if ! command -v horizon-server >/dev/null 2>&1; then
  log "Installing latest signed Horizon Server release..."
  curl -fsSL https://dl.playhorizon.dev/install/install.sh | sh
fi

LOCK_FILE="$HORIZON_DIR/current/research-lock.json"
[[ -f "$LOCK_FILE" ]] || { log "ERROR: Missing $LOCK_FILE"; exit 1; }
MC_VER="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["minecraft"]["version"])' "$LOCK_FILE")"
RESOURCES_DIR="$HORIZON_DIR/game-files/horizon-client/$MC_VER"
RESOURCES_ASSET="resources-${MC_VER}"
log "Horizon ready (target Minecraft version: $MC_VER)."

# 2. Restore or Prepare Minecraft 26.3 Game Files
if [[ -f "$RESOURCES_DIR/horizon-resources.json" && -f "$RESOURCES_DIR/registries.json" ]]; then
  log "Prepared Minecraft $MC_VER resources already present locally."
else
  restored=0
  if can_sync_state; then
    if bash "$REPO_ROOT/scripts/state_sync.sh" download "$RESOURCES_ASSET" "$RESOURCES_DIR"; then
      restored=1
    fi
  fi
  if [[ "$restored" -eq 0 ]]; then
    if ! command -v java >/dev/null 2>&1; then
      log "ERROR: Java 25 is required for first-time resource preparation."
      exit 1
    fi
    log "First-run bootstrap: preparing Minecraft $MC_VER resources from official Mojang CDN..."
    python3 "$REPO_ROOT/scripts/prepare_mc_26_3.py" \
      --horizon-root "$HORIZON_DIR/current" \
      --prepare-bin "$HOME/.local/bin/horizon-prepare" \
      --work-dir "/tmp/horizon-mc-bootstrap" \
      --output "$RESOURCES_DIR"
    rm -rf /tmp/horizon-mc-bootstrap
    if can_sync_state; then
      log "Caching prepared $MC_VER resources to encrypted GitHub Release..."
      bash "$REPO_ROOT/scripts/state_sync.sh" upload "$RESOURCES_ASSET" "$RESOURCES_DIR"
    fi
  fi
fi

# 3. Restore or Initialize World & server.toml
mkdir -p "$SERVER_DIR"
if can_sync_state && [[ ! -f "$SERVER_DIR/server.toml" ]]; then
  bash "$REPO_ROOT/scripts/state_sync.sh" download "world-latest" "$SERVER_DIR" || true
fi

if [[ ! -f "$SERVER_DIR/server.toml" ]]; then
  log "Initializing fresh server configuration in $SERVER_DIR..."
  python3 - "$REPO_ROOT/config/server.toml.template" "$SERVER_DIR/server.toml" <<'PY'
import json, os, pathlib, sys

tpl_path, out_path = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
text = tpl_path.read_text(encoding="utf-8")

def bval(name: str, default: str) -> str:
    v = os.environ.get(name, default).strip().lower()
    return "true" if v in ("1", "true", "yes", "on") else "false"

def ival(name: str, default: int) -> str:
    try:
        return str(int(os.environ.get(name, str(default)).strip()))
    except ValueError:
        return str(default)

online_mode = bval("MC_ONLINE_MODE", "false")
raw_wl = os.environ.get("MC_WHITELIST", "auto").strip().lower()
has_players = bool((os.environ.get("MC_OP_PLAYERS", "") + os.environ.get("MC_PLAYERS", "")).strip())
if raw_wl == "auto":
    # Protect offline-mode OP accounts on public repos automatically when players are listed
    whitelist = "true" if (online_mode == "false" and has_players) else "false"
else:
    whitelist = bval("MC_WHITELIST", "false")

replacements = {
    '"__MC_MOTD__"': json.dumps(os.environ.get("MC_MOTD", "Horizon 26.3 Rust Server 24/7")),
    "__MC_MAX_PLAYERS__": ival("MC_MAX_PLAYERS", 20),
    "__MC_ONLINE_MODE__": online_mode,
    "__MC_WHITELIST__": whitelist,
    "__MC_VIEW_DISTANCE__": ival("MC_VIEW_DISTANCE", 10),
    "__MC_SIM_DISTANCE__": ival("MC_SIM_DISTANCE", 10),
    '"__MC_SEED__"': json.dumps(os.environ.get("MC_SEED", "")),
    '"__MC_GAMEMODE__"': json.dumps(os.environ.get("MC_GAMEMODE", "survival")),
    '"__MC_DIFFICULTY__"': json.dumps(os.environ.get("MC_DIFFICULTY", "normal")),
}
for k, v in replacements.items():
    text = text.replace(k, v)

out_path.write_text(text, encoding="utf-8")
print(f"[init] online_mode={online_mode}, whitelist={whitelist}")
PY
  echo "eula=true" > "$SERVER_DIR/eula.txt"

  if [[ -n "${MC_OP_PLAYERS:-}" ]]; then
    IFS=',' read -ra OPS <<< "$MC_OP_PLAYERS"
    for raw_name in "${OPS[@]}"; do
      player="$(echo "$raw_name" | xargs)"
      if [[ -n "$player" ]]; then
        log "Configuring operator & whitelist entry..."
        horizon-server --dir "$SERVER_DIR" op "$player" >/dev/null 2>&1 || true
        horizon-server --dir "$SERVER_DIR" whitelist add "$player" >/dev/null 2>&1 || true
      fi
    done
  fi

  if [[ -n "${MC_PLAYERS:-}" ]]; then
    IFS=',' read -ra PLAYERS <<< "$MC_PLAYERS"
    for raw_name in "${PLAYERS[@]}"; do
      player="$(echo "$raw_name" | xargs)"
      if [[ -n "$player" ]]; then
        horizon-server --dir "$SERVER_DIR" whitelist add "$player" >/dev/null 2>&1 || true
      fi
    done
  fi
fi

# Apply dashboard changes to restored worlds as well as newly created servers.
python3 "$REPO_ROOT/scripts/apply_server_settings.py" "$SERVER_DIR"

# 4. Launch playitd v2.1+ Tunnel Daemon (never dump tunnel address to public GitHub Actions logs)
PLAYITD_BIN="$REPO_ROOT/playitd-linux-amd64"
if [[ ! -x "$PLAYITD_BIN" ]]; then
  log "Downloading playit.gg v2.1+ Linux x86_64 daemon (playitd)..."
  tmp_deb="$(mktemp -d)"
  curl -fsSL -o "$tmp_deb/playit.deb" \
    "https://github.com/playit-cloud/playit-agent/releases/latest/download/playit_amd64.deb"
  dpkg-deb -x "$tmp_deb/playit.deb" "$tmp_deb/unpacked"
  found_playitd="$(find "$tmp_deb/unpacked" -name playitd -type f | head -n 1)"
  [[ -n "$found_playitd" ]] || { log "ERROR: playitd binary not found in playit_amd64.deb"; exit 1; }
  mv "$found_playitd" "$PLAYITD_BIN"
  chmod +x "$PLAYITD_BIN"
  rm -rf "$tmp_deb"
fi

mkdir -p "$SERVER_DIR/logs" "$SERVER_DIR/.playit-certs"
chmod 700 "$SERVER_DIR/.playit-certs"
start_playit() {
  local clean_secret="${PLAYIT_SECRET:-}"
  clean_secret="${clean_secret#SECRET_KEY=}"
  clean_secret="$(printf '%s' "$clean_secret" | tr -d '[:space:]')"
  if [[ -n "$clean_secret" ]]; then
    rm -f "/tmp/playitd-horizon.sock"
    "$PLAYITD_BIN" \
      --secret="$clean_secret" \
      --platform-docker \
      --socket-path="/tmp/playitd-horizon.sock" \
      --cert-dir="$SERVER_DIR/.playit-certs" \
      > "$SERVER_DIR/logs/playit.log" 2>&1 &
    PLAYIT_PID=$!
    sleep 2
    if kill -0 "$PLAYIT_PID" 2>/dev/null; then
      log "playitd tunnel active (PID $PLAYIT_PID)."
    else
      log "WARNING: playitd exited early; falling back to official playit-agent:2.1 container..."
      if command -v docker >/dev/null 2>&1; then
        docker rm -f playit-horizon >/dev/null 2>&1 || true
        docker run -d --name playit-horizon --restart unless-stopped --net=host \
          -e "SECRET_KEY=$clean_secret" ghcr.io/playit-cloud/playit-agent:2.1 >/dev/null
        PLAYIT_PID=""
        log "playit-agent:2.1 Docker container active."
      fi
    fi
  else
    log "ERROR: PLAYIT_SECRET secret is missing. Generate a Docker Agent key at https://playit.gg/account/setup/wizard/new-account/docker/docker-name"
    exit 1
  fi
}

start_playit

# 5. Start Horizon Server
log "Starting Horizon Server..."
horizon-server --dir "$SERVER_DIR" start

for _ in {1..30}; do
  if horizon-server --dir "$SERVER_DIR" status 2>/dev/null | grep -q "^Running"; then
    break
  fi
  sleep 2
done

# Print aggregate performance metrics only (TPS/MSPT/RAM — no player names, IPs, or seeds in public logs)
if ! horizon-server --dir "$SERVER_DIR" status; then
  log "ERROR: horizon-server failed to reach Running state (check encrypted logs/ inside state-cache)."
  exit 1
fi

# Persist applied operator/whitelist settings without waiting for the first periodic checkpoint.
horizon-server --dir "$SERVER_DIR" cmd "save-all flush" >/dev/null 2>&1 || true
save_world_state || log "WARNING: Initial state upload failed; periodic checkpoint will retry."

if [[ "$INTERACTIVE" == "--codespace" ]]; then
  log "Codespace mode active — Web panel link (port 8130):"
  horizon-server --dir "$SERVER_DIR" panel || true
fi

# 6. Watchdog, Periodic Live Checkpoint & Clean 350m Handover Loop
START_EPOCH="$(date +%s)"
LAST_BACKUP_EPOCH="$START_EPOCH"
MAX_SECONDS=$((MAX_RUNTIME_MINUTES * 60))
BACKUP_SECONDS=$((BACKUP_INTERVAL_MINUTES * 60))

log "24/7 loop running (live encrypted save every ${BACKUP_INTERVAL_MINUTES}m, node handover at ${MAX_RUNTIME_MINUTES}m)."

while true; do
  sleep 30
  NOW_EPOCH="$(date +%s)"
  ELAPSED=$((NOW_EPOCH - START_EPOCH))

  # A panel stop request gets the full save/upload window, without Actions' short cancellation timeout.
  if [[ -n "${GITHUB_REPOSITORY:-}" && -n "${GH_TOKEN:-}" ]]; then
    enabled="$(gh api "repos/$GITHUB_REPOSITORY/actions/variables/SERVER_ENABLED" --jq '.value' 2>/dev/null || true)"
    if [[ "${enabled,,}" == "false" ]]; then
      log "Management panel requested shutdown."
      graceful_shutdown
      exit 0
    fi
  fi

  if [[ -n "$PLAYIT_PID" ]] && ! kill -0 "$PLAYIT_PID" 2>/dev/null; then
    log "playit.gg exited; restarting tunnel..."
    start_playit
  fi

  if ! horizon-server --dir "$SERVER_DIR" status 2>/dev/null | grep -q "^Running"; then
    log "WARNING: horizon-server not Running; restarting process..."
    horizon-server --dir "$SERVER_DIR" start || true
  fi

  if (( NOW_EPOCH - LAST_BACKUP_EPOCH >= BACKUP_SECONDS )); then
    log "Live checkpoint (${ELAPSED}s uptime)..."
    horizon-server --dir "$SERVER_DIR" status || true
    horizon-server --dir "$SERVER_DIR" cmd "save-all flush" >/dev/null 2>&1 || true
    sleep 2
    save_world_state || log "WARNING: Live checkpoint upload failed; will retry next cycle."
    LAST_BACKUP_EPOCH="$(date +%s)"
  fi

  if (( MAX_RUNTIME_MINUTES > 0 && ELAPSED >= MAX_SECONDS )); then
    log "Reached ${MAX_RUNTIME_MINUTES}m window — executing seamless node handover..."
    horizon-server --dir "$SERVER_DIR" cmd say "[Server] Chuyen node dinh ky sau 15 giay (mo lai sau ~15-20s)..." >/dev/null 2>&1 || true
    sleep 15
    SHUTTING_DOWN=1
    horizon-server --dir "$SERVER_DIR" stop || true
    save_world_state
    if [[ -n "$PLAYIT_PID" ]] && kill -0 "$PLAYIT_PID" 2>/dev/null; then
      kill "$PLAYIT_PID" 2>/dev/null || true
    fi
    log "State persisted cleanly; handing off to successor runner."
    exit 0
  fi
done
