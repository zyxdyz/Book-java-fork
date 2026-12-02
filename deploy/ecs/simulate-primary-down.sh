#!/bin/bash
#
# simulate-primary-down.sh
# 纯故障注入：只停止 .197 的 gaussdb，不在本机执行 failover。
# 自动升主由 auto-failover.timer 完成。
#
# 运行位置：.237，root。
# 用法：
#   /opt/book-app/bin/simulate-primary-down.sh --yes
#   /opt/book-app/bin/simulate-primary-down.sh --dry-run
#
set -Eeuo pipefail

MODE="${1:-}"
SSH_KEY=/root/.ssh/standby_key
REMOTE_HOST=root@192.168.0.197
REMOTE_DATA=/opt/software/openGauss/data/single_node
STATUS=$(/opt/book-app/bin/ha-demo.sh status 2>/dev/null || true)

field() {
    printf '%s\n' "$STATUS" | sed -n "s/^$1=//p" | head -1
}

LOCAL_ROLE=$(field LOCAL_ROLE)
REMOTE_ROLE=$(field REMOTE_ROLE)
SYNC=$(field SYNC_PERCENT)
MODE_STATUS=$(field MODE)
TIMER_ACTIVE=$(systemctl is-active auto-failover.timer 2>/dev/null || true)

echo "LOCAL_ROLE=$LOCAL_ROLE"
echo "REMOTE_ROLE=$REMOTE_ROLE"
echo "SYNC_PERCENT=$SYNC"
echo "MODE=$MODE_STATUS"
echo "TIMER=$TIMER_ACTIVE"

[ "$(id -u)" -eq 0 ] || { echo "请用 root 执行" >&2; exit 1; }
[ "$LOCAL_ROLE" = "Standby" ] || { echo "本机不是 Standby，拒绝注入故障" >&2; exit 1; }
[ "$REMOTE_ROLE" = "Primary" ] || { echo "远端不是 Primary，拒绝注入故障" >&2; exit 1; }
[ "$SYNC" = "100%" ] || { echo "复制不是 100%，拒绝注入故障" >&2; exit 1; }
[ "$MODE_STATUS" = "normal" ] || { echo "当前不是 normal，拒绝注入故障" >&2; exit 1; }
[ "$TIMER_ACTIVE" = "active" ] || {
    echo "auto-failover.timer 未启用；请先执行 enable-auto-failover.sh" >&2
    exit 1
}

if [ "$MODE" = "--dry-run" ]; then
    echo "DRY-RUN：将 SSH 到 .197 执行 gs_ctl stop -m fast；不会执行 failover。"
    exit 0
fi

if [ "$MODE" != "--yes" ]; then
    echo "需要显式传 --yes，或使用 --dry-run 查看动作。" >&2
    exit 1
fi

echo "=== 停止 .197 gaussdb（纯故障注入）==="
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no "$REMOTE_HOST" \
    "su - omm -c 'export GAUSSHOME=/opt/software/openGauss; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; export PATH=\$GAUSSHOME/bin:\$PATH; gs_ctl stop -D /opt/software/openGauss/data/single_node -m fast'"

echo
echo "主库已停止。没有执行本机 failover。"
echo "timer 应在大约 15 秒后接管；观察："
echo "  tail -f /opt/book-app/ha-demo/auto-failover.log"
echo "  /opt/book-app/bin/ha-demo.sh status"
