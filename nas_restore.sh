#!/bin/bash
# =====================================================================
# version: v1.1.1 (2026-12-14)
# nas_restore.sh - restore selected settings from a nas_backup into a NAS
#
# Usage (on NAS):  sudo bash /tmp/nas_restore.sh test|apply
#   test  : writes everything under /tmp/nas_restore_test only,
#           no systemctl / no system change (safe dry run on any Linux)
#   apply : writes to the real paths, enables rclone services
#
# Input : /tmp/nas_restore.tgz  (contains nas_backup/ from nas_backup.sh)
#         /tmp/nas_restore_select.txt  (one item per line:
#             docker | rclone_conf | rclone_units)
# Never restores: executables / scripts (could be tampered by the attacker),
#                 rclone binary, task scheduler, ssh keys, git credentials,
#                 DSM config, old docker image layers (@docker)
# =====================================================================
TOOL_VERSION="v1.1.1 (2026-12-14)"
MODE="${1:-test}"
PAYLOAD=/tmp/nas_restore.tgz
SEL=/tmp/nas_restore_select.txt
STAGE=/tmp/nas_restore_stage
R=/tmp/nas_restore_report.txt
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/syno/sbin:/usr/syno/bin:$PATH"

[ "$(id -u)" = "0" ] || { echo "ERROR: run as root -> sudo bash $0 $MODE"; exit 1; }
case "$MODE" in test|apply) ;; *) echo "usage: $0 test|apply"; exit 1;; esac

if [ "$MODE" = "apply" ]; then ROOT=""; else ROOT=/tmp/nas_restore_test; rm -rf "$ROOT"; mkdir -p "$ROOT"; fi
: > "$R"
log(){ echo "$*" | tee -a "$R"; }
sec(){ log ""; log "==================== $* ===================="; }
has(){ grep -qx "$1" "$SEL" 2>/dev/null; }
die(){ log "ERROR: $*"; rm -rf "$STAGE" "$PAYLOAD"; exit 1; }

log "NAS restore   $(date '+%Y-%m-%d %H:%M:%S')   mode=$MODE   tool $TOOL_VERSION"
[ "$MODE" = "test" ] && log "TEST MODE: files go under $ROOT only, nothing else on this machine changes"
log "selected: $(tr '\n' ' ' < "$SEL" 2>/dev/null)"

[ -f "$PAYLOAD" ] || die "$PAYLOAD not found (upload failed?)"
rm -rf "$STAGE"; mkdir -p "$STAGE"
tar xzf "$PAYLOAD" -C "$STAGE" 2>/dev/null || die "cannot extract $PAYLOAD"
B="$STAGE/nas_backup"; F="$B/files"
[ -d "$F" ] || die "backup files/ folder missing in payload"
log "backup taken: $(head -1 "$B/REPORT.txt" 2>/dev/null)"

N_OK=0; N_SKIP=0; N_EXEC=0
EXEC_LIST=/tmp/nas_restore_skipped_exec.txt; : > "$EXEC_LIST"
# executable / script files are NOT restored (attacker could have modified them)
is_exec(){
  local f="$1"
  case "${f,,}" in
    *.sh|*.bash|*.py|*.pyc|*.pl|*.php|*.js|*.rb|*.so|*.so.*|*.bin|*.elf|*.exe|*.ko|*.service|*.timer|*.desktop) return 0;;
  esac
  [ -x "$f" ] && return 0
  [ "$(head -c 4 "$f" 2>/dev/null | od -An -c 2>/dev/null | tr -d ' ')" = "177ELF" ] && return 0
  head -c 2 "$f" 2>/dev/null | grep -q '^#!' && return 0
  return 1
}
put(){  # put <absolute path as stored under files/>
  local rel="$1" dst="$ROOT$1"
  case "$rel" in *.L0CK3D) N_SKIP=$((N_SKIP+1)); return;; esac
  mkdir -p "$(dirname "$dst")"
  if [ "$MODE" = "apply" ] && [ -e "$dst" ] && [ ! -e "$dst.before_restore" ]; then
    cp -a "$dst" "$dst.before_restore" 2>/dev/null
  fi
  if cp -a "$F$rel" "$dst" 2>/dev/null; then N_OK=$((N_OK+1)); else log "  [FAIL] $rel"; fi
}

# ---------------------------------------------------------------------
if has docker; then
  sec "DOCKER CONFIG FOLDERS (/volumeN/docker/...)"
  if ! ls -d "$F"/volume*/docker >/dev/null 2>&1; then
    log "  nothing in backup"
  else
    for v in "$F"/volume*/docker; do
      vol=$(basename "$(dirname "$v")")
      if [ "$MODE" = "apply" ] && [ ! -d "/$vol/docker" ]; then
        log "  [NOTE] /$vol/docker does not exist yet -> creating a plain folder."
        log "         Better: install Container Manager first (it creates the 'docker' shared folder)."
      fi
      n0=$N_OK
      while IFS= read -r f; do
        if is_exec "$f"; then N_EXEC=$((N_EXEC+1)); echo "${f#$F}" >> "$EXEC_LIST"; continue; fi
        put "${f#$F}"
      done < <(find "$v" -type f 2>/dev/null)
      log "  /$vol/docker : $((N_OK-n0)) files restored"
      for d in "$v"/*/; do [ -d "$d" ] && log "     - $(basename "$d")"; done
    done
  fi
fi

# ---------------------------------------------------------------------
if has rclone_conf; then
  sec "RCLONE CONFIG FILES"
  found=0
  while IFS= read -r f; do
    rel="${f#$F}"; put "$rel"; found=1
    log "  [OK] $rel  (remotes: $(grep -oE '^\[[^]]+\]' "$f" | tr '\n' ' '))"
  done < <(find "$F" -type f -name '*rclone*.conf*' -not -name '*.L0CK3D' 2>/dev/null)
  [ $found = 0 ] && log "  no rclone.conf in backup -> copy it from the Oracle server"
  log "  REMINDER: tokens/api keys in these files may be leaked -> re-issue and update"
fi

# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
if has rclone_units; then
  sec "RCLONE SYSTEMD SERVICES (security options cleaned)"
  units=""
  for u in "$B"/scheduler/unit_*.txt; do
    [ -f "$u" ] || continue
    path=$(sed -n '1s/^# \(\/.*\.service\)$/\1/p' "$u")
    [ -n "$path" ] || { log "  [SKIP] $(basename "$u") (no unit path)"; continue; }
    name=$(basename "$path")
    mkdir -p "$(dirname "$ROOT$path")"
    # main unit body = lines after the first '# /path' header, until a drop-in header
    awk 'NR==1{next} /^# \//{exit} {print}' "$u" \
      | sed -E 's/[[:space:]]--rc-no-auth//g; s/[[:space:]]--rc-addr[= ][^[:space:]]*//g; s/[[:space:]]--rc([[:space:]]|$)/\1/g; s/[[:space:]]--no-check-certificate//g' \
      > "$ROOT$path"
    ex=$(grep -E '^ExecStart' "$ROOT$path" | head -1)
    if ! echo "$ex" | grep -qE '^ExecStart=-?/[^ ]*rclone mount ' || echo "$ex" | grep -qE '[;&|`]|\$\(' || [ "$(grep -cE '^Exec' "$ROOT$path")" -gt 2 ]; then
      log "  [SKIP] $path : ExecStart is not a plain 'rclone mount' command -> NOT restored (check by hand)"
      echo "$ex" | sed 's/^/         /' | tee -a "$R"
      rm -f "$ROOT$path"; continue
    fi
    log "  [OK] $path"
    grep -E '^ExecStart' "$ROOT$path" | sed 's/^/       /' | tee -a "$R" >/dev/null
    grep -E '^ExecStart' "$ROOT$path" | sed 's/^/       /'
    # create mount target folder
    tgt=$(grep -E '^ExecStart' "$ROOT$path" | grep -oE 'rclone[^ ]* mount [^ ]+ [^ ]+' | awk '{print $4}' | head -1)
    if [ -n "$tgt" ]; then mkdir -p "$ROOT$tgt"; log "       mount point: $tgt (created)"; fi
    units="$units $name"
  done
  [ -z "$units" ] && log "  no rclone unit files in backup (scheduler/unit_*.txt)"
  log "  removed if present: --rc --rc-no-auth --rc-addr=..  --no-check-certificate"
  log "  NOTE: rclone binary is NOT restored. Install a clean one first (docker image ghcr.io/wiserain/rclone"
  log "        or official rclone) and make sure the path in ExecStart exists."

  if [ "$MODE" = "apply" ] && [ -n "$units" ]; then
    systemctl daemon-reload
    for n in $units; do
      systemctl enable "$n" >/dev/null 2>&1 && log "  enabled: $n"
      if systemctl start "$n" 2>/dev/null; then log "  started: $n"
      else log "  [WARN] $n did not start (check token / config):  journalctl -u $n -n 30"; fi
    done
  elif [ -n "$units" ]; then
    log "  (test mode: not enabled/started)"
  fi
fi

# ---------------------------------------------------------------------
sec "NOT RESTORED ON PURPOSE (do these by hand)"
log "  - Executables/scripts in docker folders: $N_EXEC files skipped (list: $EXEC_LIST)"
log "    -> plugins/apps: reinstall from the original source instead of copying old files"
log "  - rclone binary     : install clean (docker image / official release)"
log "  - Docker containers : recreate from docker/docker_run_commands.txt or compose files (new tokens!)"
log "  - Task scheduler    : read scheduler/scheduler_tasks.txt, re-create only your own tasks"
log "  - SSH keys / git credentials / DSM users : create new ones"

sec "RESULT"
log "files restored : $N_OK"
[ $N_SKIP -gt 0 ] && log "encrypted skipped: $N_SKIP"
if [ "$MODE" = "test" ]; then
  log "test output    : $ROOT   ($(find "$ROOT" -type f | wc -l) files)"
  find "$ROOT" -maxdepth 4 -type d | sed "s#^$ROOT##" | grep -v '^$' | head -30 | sed 's/^/   /' | tee -a "$R" >/dev/null
  find "$ROOT" -maxdepth 4 -type d | sed "s#^$ROOT##" | grep -v '^$' | head -30 | sed 's/^/   /'
  log "remove later   : sudo rm -rf $ROOT"
fi
rm -rf "$STAGE" "$PAYLOAD" "$SEL" /tmp/nas_restore.sh
log "DONE (payload with secrets removed from /tmp)"
