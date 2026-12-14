#!/bin/bash
# =====================================================================
# version: v1.1.4 (2026-12-14)
# nas_backup.sh  -  Synology DSM settings collector (offline, read-only)
#
# Collects : rclone config / mount commands, Task Scheduler tasks,
#            Docker containers (inspect + rebuild commands + raw config),
#            custom scripts, compose files, shell history, forensic logs
# Writes   : ONLY to /tmp (falls back to /volume1/@tmp if /tmp is full)
# Changes  : nothing on the NAS (read-only collection)
#
# Usage on NAS :  sudo bash /tmp/nas_backup.sh
# Result       :  /tmp/nas_backup.tgz
# =====================================================================

TOOL_VERSION="v1.1.4 (2026-12-14)"
LOCKEXT="L0CK3D"
MAXFILE_MB=100     # skip any single file larger than this
MAXDIR_MB=500      # docker data dirs larger than this -> config-like files only

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/syno/sbin:/usr/syno/bin:$PATH"

if [ "$(id -u)" != "0" ]; then
  echo "ERROR: run as root  ->  sudo bash $0"
  exit 1
fi

# ---------- output location (never on /volume1 data shares) ----------
BASE=/tmp
FREE=$(df -Pm /tmp 2>/dev/null | awk 'NR==2{print $4}')
if [ -z "$FREE" ] || [ "$FREE" -lt 400 ] 2>/dev/null; then
  [ -d /volume1/@tmp ] && BASE=/volume1/@tmp
fi
B="$BASE/nas_backup"
OUT="$BASE/nas_backup.tgz"
rm -rf "$B" "$OUT" /tmp/nas_backup.tgz 2>/dev/null
mkdir -p "$B/files" "$B/system" || { echo "ERROR: cannot create $B"; exit 1; }
R="$B/REPORT.txt";            : > "$R"
ENC="$B/encrypted_found.txt"; : > "$ENC"

# ---------- paths never searched ----------
# cloud (FUSE) mounts and Plex metadata hold huge numbers of files and nothing we need
SKIP=()
while read -r _ mp fstype _; do
  case "$fstype" in fuse|fuse.*) SKIP+=( -path "$(printf '%b' "$mp")" -o );; esac
done < /proc/mounts
PRUNE=( '(' "${SKIP[@]}" -name 'Plex Media Server' -o -name '@eaDir' -o -name '#recycle' -o -name '@docker' ')' -prune -o )

# ---------- helpers ----------
log(){ echo "$*" | tee -a "$R"; }
sec(){ log ""; log "==================== $* ===================="; }
save(){ local f="$B/$1"; shift; mkdir -p "$(dirname "$f")"; "$@" > "$f" 2>&1; }

# copy one file or small dir, keeping its full path under files/
cpf(){
  local s="$1"
  [ -z "$s" ] && return 1
  if [ -e "$s.$LOCKEXT" ]; then
    echo "$s.$LOCKEXT" >> "$ENC"; log "  [ENCRYPTED] $s.$LOCKEXT"
  fi
  [ -e "$s" ] || return 1
  case "$s" in *."$LOCKEXT") echo "$s" >> "$ENC"; log "  [ENCRYPTED] $s"; return 1;; esac
  [ -e "$B/files$s" ] && return 0
  mkdir -p "$B/files$(dirname "$s")"
  cp -a "$s" "$B/files$(dirname "$s")/" 2>/dev/null && log "  [OK] $s"
}

# copy a dir tree: skip encrypted, skip > MAXFILE_MB, optional config-only mode
cpdir(){
  local d="$1" mode="$2" n=0 e=0 big
  [ -d "$d" ] || return 1
  local findargs=( "$d" -xdev \( -name '@eaDir' -o -name '#recycle' -o -name '@Recycle' -o -name 'cache' -o -name 'vfs' -o -name 'vfsMeta' \) -prune -o -type f )
  if [ "$mode" = "config" ]; then
    findargs+=( \( -iname '*.yml' -o -iname '*.yaml' -o -iname '*.json' -o -iname '*.conf' \
                -o -iname '*.ini' -o -iname '*.env' -o -iname '*.sh' -o -iname '*.py' \
                -o -iname '*.toml' -o -iname '*.xml' -o -iname '*.cfg' -o -iname '*.db' \
                -o -iname '*.sqlite*' -o -iname '*.txt' -o -iname "*.$LOCKEXT" \) )
  fi
  findargs+=( -size -"${MAXFILE_MB}"M -print0 )
  while IFS= read -r -d '' f; do
    case "$f" in *."$LOCKEXT") e=$((e+1)); echo "$f" >> "$ENC"; continue;; */read-me3.txt) continue;; esac
    mkdir -p "$B/files$(dirname "$f")"
    cp -a "$f" "$B/files$f" 2>/dev/null && n=$((n+1))
  done < <(find "${findargs[@]}" 2>/dev/null)
  big=$(find "$d" -xdev -type f -size +"${MAXFILE_MB}"M 2>/dev/null | wc -l)
  log "  [DIR] $d  ($mode)  copied=$n  encrypted=$e  skipped_big=$big"
}

log "NAS settings backup   $(date '+%Y-%m-%d %H:%M:%S')   tool $TOOL_VERSION"
log "output dir: $B"

# =====================================================================
sec "0. SYSTEM"
cat /etc.defaults/VERSION 2>/dev/null | tee -a "$R"
grep -E '^(upnpmodelname|unique)=' /etc/synoinfo.conf 2>/dev/null | tee -a "$R"
grep -m1 'model name' /proc/cpuinfo 2>/dev/null | sed 's/.*: //' > "$B/system/cpu.txt"
log "CPU: $(cat "$B/system/cpu.txt" 2>/dev/null)"
F=$(grep -m1 '^flags' /proc/cpuinfo 2>/dev/null)
{ echo "$F" | grep -qw bmi2 && echo "bmi2=yes" || echo "bmi2=no"
  echo "$F" | grep -qw movbe && echo "movbe=yes" || echo "movbe=no"; } > "$B/system/cpu_flags.txt"
log "CPU flags for DSM 7.4 (need both): $(tr '\n' ' ' < "$B/system/cpu_flags.txt")"
save system/uname.txt uname -a
save system/df.txt df -h
save system/ip_addr.txt ip addr
save system/packages.txt synopkg list --name
[ -s "$B/system/packages.txt" ] || save system/packages.txt ls -1 /var/packages
log "installed packages -> system/packages.txt"
cat "$B/system/packages.txt" 2>/dev/null | tee -a "$R"

# =====================================================================
sec "0-1. XPENOLOGY LOADER (model / SN / MAC / loader config)"
mkdir -p "$B/loader"
cat /proc/cmdline > "$B/loader/proc_cmdline.txt" 2>/dev/null
log "kernel cmdline (contains model, sn, mac):"
cat "$B/loader/proc_cmdline.txt" | tee -a "$R"
ls -l /dev/synoboot* > "$B/loader/synoboot_devices.txt" 2>&1
mkdir -p /tmp/_sb
for dev in /dev/synoboot1 /dev/synoboot2 /dev/synoboot3; do
  [ -b "$dev" ] || continue
  if mount -o ro "$dev" /tmp/_sb 2>/dev/null; then
    d="$B/loader/$(basename "$dev")"; mkdir -p "$d"
    ( cd /tmp/_sb && find . -maxdepth 3 -type f \( -iname '*.yml' -o -iname '*.yaml' -o -iname '*.cfg' -o -iname '*.conf' -o -iname '*.json' -o -iname 'VERSION' \) -size -2M \
        -exec cp --parents {} "$d"/ \; ) 2>/dev/null
    ls -laR /tmp/_sb > "$d/_listing.txt" 2>/dev/null
    umount /tmp/_sb 2>/dev/null
    log "  [OK] $dev (read-only) -> loader/$(basename "$dev")"
  else
    log "  [SKIP] $dev (cannot mount, maybe already in use)"
  fi
done
rmdir /tmp/_sb 2>/dev/null
grep -rhE '^ *(model|productver|buildnum|smallnum|sn|mac[0-9]*|SN|MAC[0-9]*):' "$B/loader" 2>/dev/null | sort -u | tee -a "$R"

# =====================================================================
sec "1. RCLONE"
mkdir -p "$B/rclone"
RC=$(command -v rclone 2>/dev/null)
log "rclone binary: ${RC:-NOT FOUND IN PATH}"
log "searching for rclone ..."
{ find / -xdev "${PRUNE[@]}" -type f -name 'rclone' -print 2>/dev/null; ls -1 /bin/rclone /usr/bin/rclone /usr/local/bin/rclone 2>/dev/null; } | sort -u | head -20 > "$B/rclone/rclone_binaries.txt"
log "--- rclone binaries (copied: custom gds build may not be downloadable) ---"
while IFS= read -r f; do
  [ -f "$f" ] || continue
  v=$("$f" version 2>/dev/null | head -1)
  log "  $f  ($(du -h "$f" | awk '{print $1}'))  $v"
  echo "$f : $v" >> "$B/rclone/rclone_versions.txt"
  "$f" help flags 2>/dev/null | grep -q 'gds' && log "    -> this binary supports --drive-gds-* flags (custom build)"
  cpf "$f"
done < "$B/rclone/rclone_binaries.txt"
[ -n "$RC" ] && "$RC" version > "$B/rclone/rclone_version.txt" 2>&1 && head -1 "$B/rclone/rclone_version.txt" | tee -a "$R"

# running rclone processes = the exact mount command that was in use
: > "$B/rclone/rclone_processes.txt"
for p in /proc/[0-9]*; do
  [ -r "$p/cmdline" ] || continue
  c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
  case "$c" in *rclone*) echo "PID ${p#/proc/}: $c" >> "$B/rclone/rclone_processes.txt";; esac
done
log "--- running rclone processes (mount command line) ---"
cat "$B/rclone/rclone_processes.txt" | tee -a "$R"
mount 2>/dev/null | grep -iE 'rclone|fuse' > "$B/rclone/mounts.txt"
log "--- current fuse/rclone mounts ---"
cat "$B/rclone/mounts.txt" | tee -a "$R"
cpf /etc/fuse.conf

log "--- rclone.conf files (searching disk, cloud mounts and Plex metadata skipped) ---"
{
  find / -xdev "${PRUNE[@]}" -name 'rclone.conf*' -print 2>/dev/null
  find /root /var/services/homes/ /volume1/homes -maxdepth 5 -name 'rclone.conf*' 2>/dev/null
  for v in /volume*; do
    [ -d "$v" ] && find "$v" -maxdepth 6 "${PRUNE[@]}" -name 'rclone*.conf*' -print 2>/dev/null
  done
  grep -ohE -- '--config[= ][^ ]+' "$B/rclone/rclone_processes.txt" 2>/dev/null | sed -E 's/--config[= ]//'
} | sort -u > "$B/rclone/conf_locations.txt"
while IFS= read -r f; do cpf "$f"; done < "$B/rclone/conf_locations.txt"

# =====================================================================
sec "2. TASK SCHEDULER / BOOT SCRIPTS / CRON / SYSTEMD"
mkdir -p "$B/scheduler"
DB=/usr/syno/etc/esynoscheduler/esynoscheduler.db
if [ -f "$DB" ]; then
  cpf "$DB"
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "$DB" ".tables" > "$B/scheduler/db_tables.txt" 2>&1
    sqlite3 -header -line "$DB" "SELECT * FROM task;" > "$B/scheduler/scheduler_tasks.txt" 2>&1
    log "--- DSM Task Scheduler (all columns) ---"
    cat "$B/scheduler/scheduler_tasks.txt" | tee -a "$R"
  else
    log "sqlite3 not found -> raw DB copied only (files$DB)"
    strings "$DB" > "$B/scheduler/scheduler_db_strings.txt" 2>/dev/null
  fi
else
  log "scheduler DB not found at $DB"
  find /usr/syno/etc -name '*.db' -path '*sched*' 2>/dev/null | while IFS= read -r f; do cpf "$f"; done
fi
cpf /etc/crontab
cpdir /var/spool/cron all
cpdir /usr/local/etc/rc.d all
cpf /etc/rc.local
log "--- custom systemd units ---"
find /etc/systemd/system /usr/local/lib/systemd/system /usr/lib/systemd/system -maxdepth 2 -type f -name '*.service' 2>/dev/null \
  | grep -iE 'rclone|mygd|gds|docker|ff|flask|custom' | while IFS= read -r f; do cpf "$f"; done
find /etc/systemd/system /usr/local/lib/systemd/system -maxdepth 2 -type f -name '*.service' 2>/dev/null \
  | while IFS= read -r f; do cpf "$f"; done
log "--- rclone systemd services: ExecStart (= exact mount commands) ---"
systemctl list-unit-files 2>/dev/null | grep -iE 'rclone|mygd|gds' > "$B/scheduler/rclone_units.txt"
cat "$B/scheduler/rclone_units.txt" | tee -a "$R"
for u in $(awk '{print $1}' "$B/scheduler/rclone_units.txt"); do
  systemctl cat "$u" > "$B/scheduler/unit_$u.txt" 2>&1
  log "[$u]"; grep -E '^(ExecStart|ExecStop|User|After|Requires|WantedBy)' "$B/scheduler/unit_$u.txt" | tee -a "$R"
done
cpdir /usr/syno/etc/synoschedule.d all
cpdir /usr/local/etc/synoschedule.d all
log "--- files mentioning rclone / gds (system areas) ---"
grep -rlIE 'rclone|gds:' /etc /usr/local/etc /usr/local/bin /usr/local/lib/systemd /root 2>/dev/null \
  | head -200 > "$B/scheduler/files_mentioning_rclone.txt"
while IFS= read -r f; do cpf "$f"; done < "$B/scheduler/files_mentioning_rclone.txt"

# scripts referenced by scheduler / cron / units / processes
log "--- scripts referenced by tasks ---"
cat "$B/scheduler"/*.txt /etc/crontab "$B/rclone/rclone_processes.txt" 2>/dev/null \
  | grep -oE '/[A-Za-z0-9_@./+-]+\.(sh|py|conf|json|env|yml|yaml)' | sort -u \
  | while IFS= read -r f; do cpf "$f"; done

# --config paths from service files / processes (any file name or extension)
log "--- rclone --config paths from services/processes ---"
grep -ohE -- '--config[= ][^ "]+' "$B/scheduler"/unit_*.txt "$B/rclone/rclone_processes.txt" /etc/systemd/system/*.service 2>/dev/null \
  | sed -E 's/^--config[= ]//' | sort -u > "$B/rclone/config_from_services.txt"
while IFS= read -r f; do log "  --config $f"; cpf "$f"; echo "$f" >> "$B/rclone/conf_locations.txt"; done < "$B/rclone/config_from_services.txt"
sort -u -o "$B/rclone/conf_locations.txt" "$B/rclone/conf_locations.txt"

# =====================================================================
sec "3. DOCKER"
mkdir -p "$B/docker"
DOCKER=$(command -v docker 2>/dev/null)
[ -z "$DOCKER" ] && [ -x /usr/local/bin/docker ] && DOCKER=/usr/local/bin/docker
TPL='docker run -d --name {{slice .Name 1}}{{with .HostConfig.RestartPolicy.Name}} --restart {{.}}{{end}}{{with .HostConfig.NetworkMode}} --network {{.}}{{end}}{{if .HostConfig.Privileged}} --privileged{{end}}{{range .HostConfig.CapAdd}} --cap-add {{.}}{{end}}{{range .HostConfig.Devices}} --device {{.PathOnHost}}:{{.PathInContainer}}{{end}}{{range $p, $c := .HostConfig.PortBindings}}{{range $c}} -p {{.HostPort}}:{{$p}}{{end}}{{end}}{{range .Mounts}} -v "{{.Source}}:{{.Destination}}{{if not .RW}}:ro{{end}}{{if eq .Propagation "rshared" "shared"}}{{if .RW}}:{{else}},{{end}}{{.Propagation}}{{end}}"{{end}}{{range .Config.Env}} -e "{{.}}"{{end}} {{.Config.Image}}{{range .Config.Cmd}} {{.}}{{end}}'

if [ -n "$DOCKER" ] && "$DOCKER" info >/dev/null 2>&1; then
  log "docker: $DOCKER (daemon running)"
  save docker/version.txt "$DOCKER" version
  save docker/ps_a.txt "$DOCKER" ps -a --no-trunc
  save docker/images.txt "$DOCKER" images --digests
  save docker/networks.txt "$DOCKER" network ls
  save docker/volumes.txt "$DOCKER" volume ls
  log "--- containers ---"
  "$DOCKER" ps -a --format '{{.Names}} | {{.Image}} | {{.Status}}' 2>&1 | tee -a "$R"
  IDS=$("$DOCKER" ps -aq)
  if [ -n "$IDS" ]; then
    "$DOCKER" inspect $IDS > "$B/docker/docker_inspect.json" 2>&1
    : > "$B/docker/docker_run_commands.txt"
    for id in $IDS; do
      "$DOCKER" inspect --format "$TPL" "$id" >> "$B/docker/docker_run_commands.txt" 2>&1
      echo "" >> "$B/docker/docker_run_commands.txt"
    done
    "$DOCKER" inspect --format '{{slice .Name 1}}  [{{.State.Status}}]  {{.Config.Image}}{{range .Mounts}}{{"\n"}}    {{.Source}}  ->  {{.Destination}}{{end}}' $IDS \
      > "$B/docker/mounts.txt" 2>&1
    log "--- container volume mappings ---"
    cat "$B/docker/mounts.txt" | tee -a "$R"
  fi
  NETS=$("$DOCKER" network ls -q 2>/dev/null)
  [ -n "$NETS" ] && "$DOCKER" network inspect $NETS > "$B/docker/network_inspect.json" 2>&1
else
  log "docker daemon NOT running -> using raw container config files only"
fi

# raw container definitions (work even when docker is stopped)
log "--- raw container config (config.v2.json / hostconfig.json) ---"
for c in /volume*/@docker/containers/*/; do
  [ -d "$c" ] || continue
  cpf "${c}config.v2.json"
  cpf "${c}hostconfig.json"
done

# compose / Container Manager projects
log "--- compose files ---"
for v in /volume*; do
  [ -d "$v" ] || continue
  find "$v" -maxdepth 5 "${PRUNE[@]}" \
    -type f \( -iname '*compose*.yml' -o -iname '*compose*.yaml' -o -iname "*compose*.y*ml.$LOCKEXT" \) -print 2>/dev/null
done | sort -u | while IFS= read -r f; do cpf "$f"; done

# container data folders (bind mounts + named volumes)
log "--- container data folders ---"
grep -hoE '"/volume[0-9]*/[^":]+' /volume*/@docker/containers/*/hostconfig.json /volume*/@docker/containers/*/config.v2.json 2>/dev/null \
  | tr -d '"' | sort -u > "$B/docker/mount_sources.txt"
[ -d /volume1/docker ] && echo /volume1/docker >> "$B/docker/mount_sources.txt"
sort -u -o "$B/docker/mount_sources.txt" "$B/docker/mount_sources.txt"
while IFS= read -r s; do
  case "$s" in */@docker/containers/*) continue;; esac
  case "$s" in
    /volume*/docker|/volume*/docker/*|/volume*/@docker/volumes/*) ;;
    *) log "  [SHARE, list only] $s"
       find "$s" -maxdepth 2 2>/dev/null | head -300 > "$B/docker/listing_$(echo "$s" | tr '/' '_').txt"
       continue;;
  esac
  if [ -f "$s" ]; then
    cpf "$s"
  elif [ -d "$s" ]; then
    sz=$(du -sm "$s" 2>/dev/null | awk '{print $1}')
    if [ -n "$sz" ] && [ "$sz" -le "$MAXDIR_MB" ]; then
      cpdir "$s" all
    else
      log "  [BIG ${sz}MB] $s -> config-like files only"
      cpdir "$s" config
      find "$s" -maxdepth 2 2>/dev/null | head -300 > "$B/docker/listing_$(echo "$s" | tr '/' '_').txt"
    fi
  fi
done < "$B/docker/mount_sources.txt"

# =====================================================================
sec "4. CUSTOM SCRIPTS ON VOLUMES"
for v in /volume*; do
  [ -d "$v" ] || continue
  find "$v" -maxdepth 5 "${PRUNE[@]}" -path '*/@*' -prune -o -type f \
    \( -name '*.sh' -o -name '*.py' -o -name '*.env' -o -name '*.sh.'"$LOCKEXT" -o -name '*.py.'"$LOCKEXT" \) \
    -size -2M -print 2>/dev/null
done | sort -u > "$B/custom_scripts_list.txt"
while IFS= read -r f; do cpf "$f"; done < "$B/custom_scripts_list.txt"

# =====================================================================
sec "5. HOME DIRECTORIES (history, rclone, git, ssh)"
for h in /root /var/services/homes/*; do
  [ -d "$h" ] || continue
  for x in .bash_history .ash_history .sh_history .profile .bashrc .gitconfig .git-credentials \
           .config/rclone .ssh .docker/config.json; do
    cpf "$h/$x"
  done
done

# =====================================================================
sec "6. FORENSIC (for finding how the attacker got in)"
mkdir -p "$B/forensic"
ps aux > "$B/forensic/ps.txt" 2>&1 || ps -ef > "$B/forensic/ps.txt" 2>&1
( netstat -tulnp 2>/dev/null || ss -tulnp 2>/dev/null ) > "$B/forensic/listening_ports.txt"
( netstat -tnp 2>/dev/null || ss -tnp 2>/dev/null ) > "$B/forensic/connections.txt"
save forensic/users.txt synouser --enum all
save forensic/admins.txt synogroup --get administrators
save forensic/last.txt last -n 100
cpf /etc/passwd
cpf /etc/group
cpf /etc/ssh/sshd_config
cpf /var/log/messages
cpf /var/log/auth.log
cpf /var/log/synolog
find /root /var/services/homes/ -maxdepth 3 -name 'authorized_keys*' 2>/dev/null | while IFS= read -r f; do cpf "$f"; done
find /etc /usr/local /root /var/services/homes/ -xdev -type f -mtime -30 2>/dev/null | head -500 > "$B/forensic/recently_modified_system_files.txt"
find /volume1 -maxdepth 3 -name 'read-me3.txt' -exec ls -l --time-style=full-iso {} \; 2>/dev/null | head -20 > "$B/forensic/ransom_notes.txt"
NOTE=$(find /volume1 -maxdepth 3 -name 'read-me3.txt' 2>/dev/null | head -1)
[ -n "$NOTE" ] && cp "$NOTE" "$B/forensic/ransom_note_sample.txt" 2>/dev/null
log "admin group: $(cat "$B/forensic/admins.txt" 2>/dev/null | tr '\n' ' ')"
log "earliest ransom note times -> forensic/ransom_notes.txt"

# =====================================================================
sec "SECURITY CHECK"
if grep -h -- '--rc-no-auth' "$B/rclone/rclone_processes.txt" "$B/scheduler"/unit_*.txt 2>/dev/null | grep -q .; then
  log "[WARN] rclone remote control (--rc) runs WITHOUT auth -> anyone reaching that port can control rclone as root"
fi
grep -h -- '--no-check-certificate' "$B/rclone/rclone_processes.txt" "$B/scheduler"/unit_*.txt 2>/dev/null | grep -q . && \
  log "[WARN] --no-check-certificate in use (TLS not verified)"
grep -E '^Port|^PermitRootLogin|^PasswordAuthentication' /etc/ssh/sshd_config 2>/dev/null | tee -a "$R"
log "uptime: $(uptime)"

sec "SUMMARY"
GDS=$(grep -rl '^\[gds\]' "$B/files" 2>/dev/null)
if [ -n "$GDS" ]; then log "[gds] remote FOUND in:"; echo "$GDS" | sed "s#$B/files#  #" | tee -a "$R"
else log "[gds] remote NOT found in any copied rclone.conf (use Oracle server copy)"; fi
log "containers in run_commands : $(grep -c '^docker run' "$B/docker/docker_run_commands.txt" 2>/dev/null || echo 0)"
log "raw container configs      : $(find "$B/files" -name hostconfig.json 2>/dev/null | wc -l)"
log "encrypted files noticed    : $(sort -u "$ENC" | wc -l)  (see encrypted_found.txt)"
log "total copied files         : $(find "$B/files" -type f | wc -l)"

tar czf "$OUT" -C "$BASE" nas_backup 2>/dev/null
chmod 644 "$OUT"
[ -n "$SUDO_USER" ] && chown "$SUDO_USER" "$OUT" 2>/dev/null
[ "$OUT" != /tmp/nas_backup.tgz ] && ln -sf "$OUT" /tmp/nas_backup.tgz
echo ""
echo "DONE  ->  $OUT  ($(du -h "$OUT" | awk '{print $1}'))"
