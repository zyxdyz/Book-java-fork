#!/bin/bash
#
# restore-ha-topology.sh
# 演练后恢复初始主备拓扑：
#   .197 = Primary
#   .237 = Standby
#
# 运行位置：.237，root。
# 用法：
#   /opt/book-app/bin/restore-ha-topology.sh --yes
#   /opt/book-app/bin/restore-ha-topology.sh --dry-run
#
# 注意：这不是数据恢复脚本；数据恢复用 restore-gauss.sh。
#
set -Eeuo pipefail

MODE="${1:-}"
INIT_SCRIPT=/opt/book-app/bin/ha-demo-init.sh
HA_DIR=/opt/book-app/ha-demo

[ "$(id -u)" -eq 0 ] || { echo "请用 root 执行" >&2; exit 1; }
[ -x "$INIT_SCRIPT" ] || { echo "缺少 $INIT_SCRIPT" >&2; exit 1; }

if [ "$MODE" = "--dry-run" ]; then
    echo "DRY-RUN：将停用 auto-failover.timer，创建 disabled 标记，然后执行 $INIT_SCRIPT。"
    echo "当前状态："
    /opt/book-app/bin/ha-demo.sh status 2>/dev/null | egrep "LOCAL_ROLE|REMOTE_ROLE|SYNC_PERCENT|MODE" || true
    exit 0
fi

if [ "$MODE" != "--yes" ]; then
    echo "需要显式传 --yes，或使用 --dry-run 查看动作。" >&2
    exit 1
fi

echo "=== 停用自动切换 ==="
systemctl disable --now auto-failover.timer 2>/dev/null || true
touch "$HA_DIR/auto-failover.disabled"
systemctl is-active auto-failover.timer 2>/dev/null || true

echo "=== 恢复初始主备 ==="
"$INIT_SCRIPT"

echo "=== 最终状态 ==="
/opt/book-app/bin/ha-demo.sh status 2>/dev/null | egrep "LOCAL_ROLE|LOCAL_DB_STATE|REMOTE_ROLE|REMOTE_DB_STATE|SYNC_PERCENT|MODE|RUNNING" || true
systemctl is-active book-backend nginx || true
curl -s -o /dev/null -w 'site=%{http_code}\n' http://127.0.0.1/ || true

echo
echo "恢复完成。数据恢复请使用：/opt/book-app/bin/restore-gauss.sh"
