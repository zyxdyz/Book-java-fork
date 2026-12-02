#!/bin/bash
#
# enable-auto-failover.sh
# 只启用 openGauss 自动升主 timer，不执行切换。
#
# 运行位置：.237，root。
# 用法：
#   /opt/book-app/bin/enable-auto-failover.sh
#
set -Eeuo pipefail

HA_DIR=/opt/book-app/ha-demo
DISABLED="$HA_DIR/auto-failover.disabled"
STATUS=$(/opt/book-app/bin/ha-demo.sh status 2>/dev/null || true)

field() {
    printf '%s\n' "$STATUS" | sed -n "s/^$1=//p" | head -1
}

LOCAL_ROLE=$(field LOCAL_ROLE)
REMOTE_ROLE=$(field REMOTE_ROLE)
SYNC=$(field SYNC_PERCENT)
MODE=$(field MODE)

echo "LOCAL_ROLE=$LOCAL_ROLE"
echo "REMOTE_ROLE=$REMOTE_ROLE"
echo "SYNC_PERCENT=$SYNC"
echo "MODE=$MODE"

[ "$(id -u)" -eq 0 ] || { echo "请用 root 执行" >&2; exit 1; }
[ "$LOCAL_ROLE" = "Standby" ] || { echo "本机不是 Standby，拒绝启用自动切换" >&2; exit 1; }
[ "$REMOTE_ROLE" = "Primary" ] || { echo "远端不是 Primary，拒绝启用自动切换" >&2; exit 1; }
[ "$SYNC" = "100%" ] || { echo "复制不是 100%，拒绝启用自动切换" >&2; exit 1; }
[ "$MODE" = "normal" ] || { echo "主备状态不是 normal，拒绝启用自动切换" >&2; exit 1; }

rm -f "$DISABLED"
systemctl enable --now auto-failover.timer

echo "=== timer ==="
systemctl is-enabled auto-failover.timer
systemctl is-active auto-failover.timer
systemctl list-timers auto-failover.timer --no-pager

echo
echo "timer 已启用。现在需要停止 .197 主库时，执行："
echo "  /opt/book-app/bin/simulate-primary-down.sh --yes"
echo "观察日志："
echo "  tail -f $HA_DIR/auto-failover.log"
