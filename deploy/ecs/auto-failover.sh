#!/bin/bash
#
# auto-failover.sh
# openGauss 两节点课程级自动升主检查脚本。
#
# 运行位置：应用服务器 / 原备库 192.168.0.237
# 调用方式：由 auto-failover.timer 定时以 root 执行
#   /opt/book-app/bin/auto-failover.sh check
#
# 安全策略：
#   - 默认只检查，不主动升主；必须由 systemd timer 显式启用；
#   - 本地必须是 Standby；正常情况下要求 Normal，主库消失后允许 Need repair
#     （但必须最近一次健康检查时 sync=100%）；
#   - 远端仍是健康 Primary 时绝不升主；
#   - 远端 SSH 不可达但 5432 仍开放时，认为主库可能还活着，不升主；
#   - 连续失败达到阈值后才执行 gs_ctl failover；
#   - 与手工演练共用 /var/lock/ha-demo.lock，手动演练期间不自动切换；
#   - /opt/book-app/ha-demo/auto-failover.disabled 存在时直接跳过。
#
# 注意：这是课程演示级方案，不是生产级 HA；两节点无仲裁，网络分区时仍可能双主，
# 异步复制可能丢最近事务。
#
set -Eeuo pipefail

GAUSSHOME=/opt/software/openGauss
DATA="$GAUSSHOME/data/single_node"
LOCAL_IP=192.168.0.237
REMOTE_IP=192.168.0.197
SSH_KEY=/root/.ssh/standby_key
HA_DIR=/opt/book-app/ha-demo
LOG_FILE="$HA_DIR/auto-failover.log"
FAIL_FILE="$HA_DIR/auto-failover.failcount"
REASON_FILE="$HA_DIR/auto-failover.lastreason"
ATTEMPT_FILE="$HA_DIR/auto-failover.lastattempt"
LAST_GOOD_FILE="$HA_DIR/auto-failover.lastgood"
RUNNING_FILE="$HA_DIR/running"
DISABLE_FILE="$HA_DIR/auto-failover.disabled"
LOCK_FILE=/var/lock/ha-demo.lock

MAX_FAILURES="${MAX_FAILURES:-3}"
REMOTE_TIMEOUT="${REMOTE_TIMEOUT:-3}"
FAILOVER_COOLDOWN="${FAILOVER_COOLDOWN:-60}"
LAST_GOOD_MAX_AGE="${LAST_GOOD_MAX_AGE:-30}"
DRY_RUN="${DRY_RUN:-0}"

case "$MAX_FAILURES" in
  ''|*[!0-9]*|0) MAX_FAILURES=3 ;;
esac
case "$REMOTE_TIMEOUT" in
  ''|*[!0-9]*|0) REMOTE_TIMEOUT=3 ;;
esac
case "$FAILOVER_COOLDOWN" in
  ''|*[!0-9]*) FAILOVER_COOLDOWN=60 ;;
esac
case "$LAST_GOOD_MAX_AGE" in
  ''|*[!0-9]*|0) LAST_GOOD_MAX_AGE=30 ;;
esac

require_root() {
  [ "$(id -u)" -eq 0 ] || { echo "auto-failover.sh must run as root" >&2; exit 1; }
}

init_state() {
  mkdir -p "$HA_DIR"
  chmod 750 "$HA_DIR" 2>/dev/null || true
  touch "$LOG_FILE"
  chmod 640 "$LOG_FILE" 2>/dev/null || true
}

log() {
  local line
  line="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  printf '%s\n' "$line"
  init_state
  printf '%s\n' "$line" >>"$LOG_FILE"
}

# 只在原因变化时写日志，避免 timer 每 5 秒刷屏。
log_once() {
  local key=$1
  shift
  local last=""
  [ -f "$REASON_FILE" ] && last=$(cat "$REASON_FILE" 2>/dev/null || true)
  if [ "$key" != "$last" ]; then
    log "$*"
    printf '%s\n' "$key" >"$REASON_FILE"
  fi
}

clear_reason() {
  rm -f "$REASON_FILE"
}

reset_failures() {
  rm -f "$FAIL_FILE"
}

get_failures() {
  if [ -f "$FAIL_FILE" ]; then
    tr -dc '0-9' <"$FAIL_FILE" | head -c 9
  else
    echo 0
  fi
}

set_failures() {
  printf '%s\n' "$1" >"$FAIL_FILE"
}

mark_last_good() {
  date +%s >"$LAST_GOOD_FILE"
}

last_good_age() {
  [ -f "$LAST_GOOD_FILE" ] || return 1
  local last now
  last=$(tr -dc '0-9' <"$LAST_GOOD_FILE" | head -c 12)
  case "$last" in ''|*[!0-9]*) return 1 ;; esac
  now=$(date +%s)
  echo $((now - last))
}

local_query() {
  su - omm -c "export GAUSSHOME=$GAUSSHOME; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; export PATH=\$GAUSSHOME/bin:\$PATH; gs_ctl query -D $DATA" 2>&1
}

remote_query() {
  ssh -i "$SSH_KEY" -o BatchMode=yes -o ConnectTimeout="$REMOTE_TIMEOUT" -o StrictHostKeyChecking=no \
    "root@$REMOTE_IP" \
    "echo __SSH_OK__; su - omm -c 'export GAUSSHOME=$GAUSSHOME; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; export PATH=\$GAUSSHOME/bin:\$PATH; gs_ctl query -D $DATA'" 2>&1
}

parse_field() {
  local text="$1"
  local key="$2"
  printf '%s\n' "$text" | awk -F: -v k="$key" '
    {
      name=$1
      gsub(/^[ \t]+|[ \t]+$/, "", name)
      if (name == k) {
        value=$2
        gsub(/^[ \t]+|[ \t]+$/, "", value)
        print value
        exit
      }
    }'
}

remote_tcp_open() {
  timeout "$REMOTE_TIMEOUT" bash -c "cat < /dev/null > /dev/tcp/$REMOTE_IP/5432" 2>/dev/null
}

collect_local() {
  local out
  out=$(local_query || true)
  L_ROLE=$(parse_field "$out" local_role)
  L_DB=$(parse_field "$out" db_state)
  L_SYNC=$(parse_field "$out" sync_percent)
  L_PEER=$(parse_field "$out" peer_state)
  L_DETAIL=$(parse_field "$out" detail_information)
  [ -n "$L_ROLE" ] || L_ROLE=Stopped
  [ -n "$L_DB" ] || L_DB=Unknown
}

collect_remote() {
  local out
  out=$(remote_query || true)
  R_SSH=0
  R_ROLE=Unreachable
  R_DB=Unknown
  if [[ "$out" == *"__SSH_OK__"* ]]; then
    R_SSH=1
    out=${out#*__SSH_OK__}
    R_ROLE=$(parse_field "$out" local_role)
    R_DB=$(parse_field "$out" db_state)
    if [ -z "$R_ROLE" ]; then
      # 只把明确的“数据库未运行”识别为 Stopped；su/gs_ctl 权限错误等
      # 其他失败一律视为 Unknown，避免误升主。
      if printf '%s\n' "$out" | grep -Eq 'Is server running\?|PID file .* does not exist|server is not running'; then
        R_ROLE=Stopped
      else
        R_ROLE=Unknown
      fi
    fi
    [ -n "$R_DB" ] || R_DB=Unknown
  fi
}

cooldown_elapsed() {
  [ -f "$ATTEMPT_FILE" ] || return 0
  local last now
  last=$(tr -dc '0-9' <"$ATTEMPT_FILE" | head -c 12)
  case "$last" in ''|*[!0-9]*) return 0 ;; esac
  now=$(date +%s)
  [ $((now - last)) -ge "$FAILOVER_COOLDOWN" ]
}

do_failover() {
  local out rc i
  log "AUTO_FAILOVER start: remote $REMOTE_IP unavailable, promoting $LOCAL_IP"
  printf '%s\n' "$(date +%s)" >"$ATTEMPT_FILE"

  set +e
  out=$(su - omm -c "export GAUSSHOME=$GAUSSHOME; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; export PATH=\$GAUSSHOME/bin:\$PATH; gs_ctl failover -D $DATA" 2>&1)
  rc=$?
  set -e
  printf '%s\n' "$out" | while IFS= read -r line; do log "  $line"; done
  if [ "$rc" -ne 0 ]; then
    log "AUTO_FAILOVER failed: gs_ctl failover rc=$rc"
    return 1
  fi

  for i in $(seq 1 30); do
    collect_local
    [ "$L_ROLE" = "Primary" ] && [ "$L_DB" = "Normal" ] && break
    sleep 1
  done
  if [ "$L_ROLE" != "Primary" ] || [ "$L_DB" != "Normal" ]; then
    log "AUTO_FAILOVER failed: local role=$L_ROLE db=$L_DB"
    return 1
  fi

  log "AUTO_FAILOVER success: local role=Primary db=Normal"
  reset_failures
  clear_reason
  return 0
}

do_check() {
  require_root
  init_state

  if [ -f "$DISABLE_FILE" ]; then
    # 停用期间不保留旧失败计数，避免重新启用后凭旧计数直接升主。
    reset_failures
    exit 0
  fi
  if [ -f "$RUNNING_FILE" ]; then
    # 网站内手工演练正在进行，由 ha-demo.sh 自己处理。
    reset_failures
    exit 0
  fi

  exec 9>"$LOCK_FILE"
  if ! flock -n 9; then
    reset_failures
    exit 0
  fi

  collect_local

  if [ "$L_ROLE" = "Primary" ]; then
    reset_failures
    clear_reason
    exit 0
  fi
  if [ "$L_ROLE" != "Standby" ]; then
    reset_failures
    log_once "local-$L_ROLE-$L_DB" "SKIP: local role=$L_ROLE db=$L_DB, cannot failover"
    exit 0
  fi

  collect_remote

  if [ "$R_SSH" = "1" ] && [ "$R_ROLE" = "Primary" ] && [ "$R_DB" = "Normal" ]; then
    reset_failures
    clear_reason
    if [ "$L_DB" = "Normal" ] && [ "$L_SYNC" = "100%" ] && [ "$L_PEER" = "Normal" ]; then
      # 记录最近一次健康状态，供主库消失后判断 Need repair 是否可信。
      mark_last_good
    fi
    exit 0
  fi

  # 主库已不可用后，openGauss 备库可能短暂/持续显示 Need repair；
  # 此时不能仅凭 db_state != Normal 就放弃，否则真实故障时永远切不过去。
  if [ "$L_DB" != "Normal" ] && [ "$L_DB" != "Need repair" ]; then
    reset_failures
    log_once "local-$L_ROLE-$L_DB" "SKIP: local role=$L_ROLE db=$L_DB detail=${L_DETAIL:-unknown}, cannot failover"
    exit 0
  fi

  if [ "$R_SSH" = "0" ] && remote_tcp_open; then
    # SSH 不通但数据库端口还开着，主库可能只是 SSH 故障；升主有双主风险。
    reset_failures
    log_once "remote-tcp-open" "WARN: remote $REMOTE_IP SSH unreachable but 5432 is open; skip failover"
    exit 0
  fi

  if [ "$R_SSH" = "1" ] && [ "$R_ROLE" != "Stopped" ]; then
    # 对端可达但不是已停止的主库（例如 Primary 状态异常、还是 Standby），
    # 不自动升主，交给人工判断，避免误切。
    reset_failures
    log_once "remote-$R_ROLE-$R_DB" "WARN: remote $REMOTE_IP reachable but role=$R_ROLE db=$R_DB; skip failover"
    exit 0
  fi

  local fails
  fails=$(get_failures)
  case "$fails" in
    ''|*[!0-9]*) fails=0 ;;
  esac
  fails=$((fails + 1))

  if [ "$DRY_RUN" = "1" ]; then
    log "DRY_RUN: remote down, would record failure $fails/$MAX_FAILURES and $( [ "$fails" -ge "$MAX_FAILURES" ] && echo 'consider failover' || echo 'wait' )"
    exit 0
  fi

  set_failures "$fails"
  log_once "down-$fails" "REMOTE_DOWN $REMOTE_IP: failure $fails/$MAX_FAILURES (local=$L_ROLE/$L_DB sync=${L_SYNC:-unknown})"

  if [ "$fails" -lt "$MAX_FAILURES" ]; then
    exit 0
  fi

  if ! cooldown_elapsed; then
    log_once "cooldown" "SKIP: failover cooldown ${FAILOVER_COOLDOWN}s not elapsed"
    exit 0
  fi

  local sync_ok=0 last_good=""
  if [ "$L_DB" = "Normal" ] && [ "$L_SYNC" = "100%" ] && [ "$L_PEER" = "Normal" ]; then
    sync_ok=1
  fi
  if [ "$L_DB" = "Need repair" ]; then
    # last_good 只有在 Normal + sync 100% + peer Normal 时才会写入。
    last_good=$(last_good_age || true)
    if [ -n "$last_good" ] && [ "$last_good" -le "$LAST_GOOD_MAX_AGE" ]; then
      sync_ok=1
    fi
  fi
  if [ "$sync_ok" -ne 1 ]; then
    log_once "sync-$L_DB-$L_SYNC-$L_PEER" "SKIP: local db=$L_DB sync=${L_SYNC:-unknown} peer=${L_PEER:-unknown} last_good_age=${last_good:-unknown}, expected recent healthy sync"
    exit 0
  fi
  if [ "$L_DB" = "Need repair" ]; then
    log "local db_state=Need repair after primary loss; last_good_age=${last_good:-unknown}s, allowing failover"
  fi

  # 最终复核：从失败计数到真正执行 failover 之间，远端可能已经恢复。
  # 再次确认远端仍是 Stopped/不可达，避免误切。
  collect_local
  if [ "$L_ROLE" != "Standby" ]; then
    log "ABORT: local role changed to $L_ROLE before failover"
    reset_failures
    clear_reason
    exit 0
  fi
  collect_remote
  if [ "$R_SSH" = "1" ] && [ "$R_ROLE" = "Primary" ] && [ "$R_DB" = "Normal" ]; then
    log "ABORT: remote $REMOTE_IP recovered as Primary before failover"
    reset_failures
    clear_reason
    exit 0
  fi
  if [ "$R_SSH" = "0" ] && remote_tcp_open; then
    log "ABORT: remote $REMOTE_IP 5432 reopened before failover"
    reset_failures
    exit 0
  fi
  if [ "$R_SSH" = "1" ] && [ "$R_ROLE" != "Stopped" ]; then
    log "ABORT: remote $REMOTE_IP role changed to $R_ROLE before failover"
    reset_failures
    exit 0
  fi

  do_failover
}

print_status() {
  local fails last_reason last_attempt last_good disabled running
  fails=$(get_failures)
  last_reason=$(cat "$REASON_FILE" 2>/dev/null || true)
  last_attempt=$(cat "$ATTEMPT_FILE" 2>/dev/null || true)
  last_good=$(last_good_age || true)
  disabled=$([ -f "$DISABLE_FILE" ] && echo 1 || echo 0)
  running=$([ -f "$RUNNING_FILE" ] && echo 1 || echo 0)

  collect_local
  collect_remote

  cat <<EOF
LOCAL_HOST=$LOCAL_IP
REMOTE_HOST=$REMOTE_IP
LOCAL_ROLE=$L_ROLE
LOCAL_DB_STATE=$L_DB
LOCAL_DETAIL=${L_DETAIL:-}
LOCAL_SYNC_PERCENT=${L_SYNC:-}
LOCAL_PEER_STATE=${L_PEER:-}
REMOTE_SSH_REACHABLE=$R_SSH
REMOTE_ROLE=$R_ROLE
REMOTE_DB_STATE=$R_DB
FAIL_COUNT=$fails
MAX_FAILURES=$MAX_FAILURES
LAST_GOOD_AGE=${last_good:-}
LAST_GOOD_MAX_AGE=$LAST_GOOD_MAX_AGE
LAST_REASON=${last_reason:-}
LAST_ATTEMPT=${last_attempt:-}
DISABLED=$disabled
MANUAL_RUNNING=$running
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
EOF
}

case "${1:-check}" in
  check)
    do_check
    ;;
  status)
    require_root
    init_state
    print_status
    ;;
  *)
    echo "usage: $0 {check|status}" >&2
    exit 1
    ;;
esac
