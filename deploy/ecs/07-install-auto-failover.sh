#!/bin/bash
#
# 07-install-auto-failover.sh
# 安装 openGauss 自动升主检查脚本和 systemd timer。
#
# 用法（在应用服务器 192.168.0.237 上以 root 执行）：
#   bash 07-install-auto-failover.sh /root
#
# 重要：本脚本只安装，并会先停用已有 timer/service；不会主动 enable/start timer。
# 确认 .237 是 Standby、复制 100% 后，再手工执行：
#   systemctl enable --now auto-failover.timer
#
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "请用 root 执行" >&2; exit 1; }

SRC_DIR="${1:-$(cd "$(dirname "$0")" && pwd)}"
for f in auto-failover.sh auto-failover.service auto-failover.timer; do
  [ -f "$SRC_DIR/$f" ] || { echo "缺少文件: $SRC_DIR/$f" >&2; exit 1; }
done

echo "===== 1. 安装脚本 ====="
install -d -m 755 /opt/book-app/bin
install -d -m 750 /opt/book-app/ha-demo
install -o root -g root -m 700 "$SRC_DIR/auto-failover.sh" /opt/book-app/bin/auto-failover.sh
if id bookapp >/dev/null 2>&1; then
  chown bookapp:bookapp /opt/book-app/ha-demo
fi
ls -l /opt/book-app/bin/auto-failover.sh
stat -c '%U:%G %a %n' /opt/book-app/ha-demo

echo "===== 2. 安装 systemd unit 并停用已有 timer ====="
install -o root -g root -m 644 "$SRC_DIR/auto-failover.service" /etc/systemd/system/auto-failover.service
install -o root -g root -m 644 "$SRC_DIR/auto-failover.timer" /etc/systemd/system/auto-failover.timer
systemctl daemon-reload
systemctl disable --now auto-failover.timer 2>/dev/null || true
systemctl stop auto-failover.service 2>/dev/null || true
# 重新安装时清理旧安全状态，避免旧的失败计数影响下一次启用。
rm -f /opt/book-app/ha-demo/auto-failover.failcount
rm -f /opt/book-app/ha-demo/auto-failover.lastattempt
rm -f /opt/book-app/ha-demo/auto-failover.lastreason
rm -f /opt/book-app/ha-demo/auto-failover.lastgood
touch /opt/book-app/ha-demo/auto-failover.disabled
if systemctl is-enabled --quiet auto-failover.timer 2>/dev/null; then
  echo "auto-failover.timer: 仍是 enabled" >&2
else
  echo "auto-failover.timer: disabled（预期）"
fi

echo "===== 3. 前置检查 ====="
if [ ! -f /root/.ssh/standby_key ]; then
  echo "WARN: 缺少 /root/.ssh/standby_key，脚本无法 SSH 到 192.168.0.197" >&2
fi
if ! grep -q '192.168.0.197:5432,192.168.0.237:5432' /etc/book-app.env 2>/dev/null; then
  echo "WARN: /etc/book-app.env 的 BOOK_DB_URL 不是预期的多主机 URL，请确认。" >&2
fi

echo "===== 4. 只读状态检查（不会升主）====="
/opt/book-app/bin/auto-failover.sh status || true

echo "===== 完成 ====="
echo "timer 已安装并停用，auto-failover.disabled 已创建，不会自动切换。"
echo "演练窗口内确认主备正常后，先移除 disabled 再执行："
echo "  rm -f /opt/book-app/ha-demo/auto-failover.disabled"
echo "  systemctl enable --now auto-failover.timer"
echo "查看："
echo "  systemctl list-timers auto-failover.timer --no-pager"
echo "  journalctl -u auto-failover.service -n 50 --no-pager"
echo "  tail -f /opt/book-app/ha-demo/auto-failover.log"
echo "紧急停止："
echo "  systemctl disable --now auto-failover.timer"
echo "  touch /opt/book-app/ha-demo/auto-failover.disabled"
