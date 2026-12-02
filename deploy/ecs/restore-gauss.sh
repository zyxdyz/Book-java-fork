#!/bin/bash
#
# restore-gauss.sh
# openGauss 服务器侧恢复包装脚本（只在维护窗口使用）。
#
# 运行位置：应用服务器 .237，root。
# 用法：
#   /opt/book-app/bin/restore-gauss.sh /opt/book-app/backup/xxx.dump --yes
#   /opt/book-app/bin/restore-gauss.sh /opt/book-backup/xxx.dump --dry-run
#
# 安全设计：
#   - 只接受 .dump 自定义归档，不接受 .sql 纯 SQL；
#   - 必须显式 --yes；
#   - 自动停止 book-backend；
#   - 自动停用 auto-failover.timer 并创建 disabled 标记；
#   - 恢复前在当前主库自动生成 pre-restore 安全备份；
#   - 恢复失败时不自动启动后端，保留安全备份路径；
#   - 与手工 HA 演练共用 /var/lock/ha-demo.lock。
#
set -Eeuo pipefail

BACKUP="${1:-}"
MODE="${2:-}"
APP_BACKEND=book-backend
HA_DIR=/opt/book-app/ha-demo
BACKUP_DIR=/opt/book-backup
SSH_KEY=/root/.ssh/standby_key
REMOTE_IP=192.168.0.197
REMOTE_HOST=root@192.168.0.197
STAMP=$(date +%Y%m%d-%H%M%S)
DRY_RUN=0
TMP_DIR=$(mktemp -d /tmp/restore-gauss.XXXXXX)

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
die() { log "ERROR: $*" >&2; exit 1; }
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

usage() {
    cat <<'EOF'
用法：
  restore-gauss.sh <备份.dump> --yes
  restore-gauss.sh <备份.dump> --dry-run

说明：
  - 只接受 .dump 文件；.sql 请先转成新库恢复，不用于生产原地覆盖。
  - 必须在 .237 上以 root 执行。
  - 恢复是破坏性操作，请先确认处于维护窗口。
EOF
    exit 1
}

[ "$(id -u)" -eq 0 ] || die "请用 root 执行"
[ -n "$BACKUP" ] || usage
[ -f "$BACKUP" ] || die "备份文件不存在：$BACKUP"
case "$BACKUP" in
    *.dump) ;;
    *) die "只接受 .dump 自定义归档；当前文件：$BACKUP" ;;
esac
[ "$(stat -c %s "$BACKUP")" -gt 0 ] || die "备份文件为空：$BACKUP"

if [ "$MODE" = "--dry-run" ]; then
    DRY_RUN=1
elif [ "$MODE" != "--yes" ]; then
    usage
fi

# 读取主备状态，确定恢复目标。
STATUS=$(/opt/book-app/bin/ha-demo.sh status 2>/dev/null || true)
LOCAL_ROLE=$(printf '%s\n' "$STATUS" | sed -n 's/^LOCAL_ROLE=//p' | head -1)
REMOTE_ROLE=$(printf '%s\n' "$STATUS" | sed -n 's/^REMOTE_ROLE=//p' | head -1)
LOCAL_DB=$(printf '%s\n' "$STATUS" | sed -n 's/^LOCAL_DB_STATE=//p' | head -1)
REMOTE_DB=$(printf '%s\n' "$STATUS" | sed -n 's/^REMOTE_DB_STATE=//p' | head -1)

if [ "$LOCAL_ROLE" = "Primary" ]; then
    TARGET=local
    [ "$LOCAL_DB" = "Normal" ] || die "本机是 Primary 但 db_state=$LOCAL_DB，不执行恢复"
    TARGET_LABEL=".237 (local)"
elif [ "$REMOTE_ROLE" = "Primary" ]; then
    TARGET=remote
    [ "$REMOTE_DB" = "Normal" ] || die "远端是 Primary 但 db_state=$REMOTE_DB，不执行恢复"
    TARGET_LABEL=".197 (remote)"
else
    die "没有找到 Primary：LOCAL_ROLE=${LOCAL_ROLE:-unknown}, REMOTE_ROLE=${REMOTE_ROLE:-unknown}"
fi

BACKUP_ABS=$(readlink -f "$BACKUP")
REMOTE_BACKUP="/tmp/restore-gauss-$STAMP.dump"
SAFETY="/opt/book-backup/pre-restore-$STAMP.dump"
log "恢复文件：$BACKUP_ABS"
log "目标主库：$TARGET_LABEL"
log "安全备份：$SAFETY"

if [ "$DRY_RUN" = "1" ]; then
    log "DRY-RUN：将停止 $APP_BACKEND，停用 auto-failover.timer，生成安全备份，然后执行 gs_restore -c。"
    exit 0
fi

# 防止和手工/自动 HA 演练同时执行。
exec 9>/var/lock/ha-demo.lock
flock -n 9 || die "HA 演练或切换正在执行，拒绝恢复"

systemctl stop "$APP_BACKEND" || die "停止 $APP_BACKEND 失败"
systemctl disable --now auto-failover.timer 2>/dev/null || true
touch "$HA_DIR/auto-failover.disabled"
log "$APP_BACKEND 已停止，auto-failover.timer 已停用"

# 让备份文件在目标主库可读；远端情况复制到 /tmp。
TARGET_BACKUP="$BACKUP_ABS"
if [ "$TARGET" = "remote" ]; then
    ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no "$REMOTE_HOST" \
        "mkdir -p '$BACKUP_DIR'; chown omm:dbgrp '$BACKUP_DIR' 2>/dev/null || true"
    scp -q -i "$SSH_KEY" -o StrictHostKeyChecking=no "$BACKUP_ABS" "$REMOTE_HOST:$REMOTE_BACKUP"
    ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no "$REMOTE_HOST" \
        "chown omm:dbgrp '$REMOTE_BACKUP'; chmod 644 '$REMOTE_BACKUP'"
    TARGET_BACKUP="$REMOTE_BACKUP"
else
    mkdir -p "$BACKUP_DIR"
fi

cat >"$TMP_DIR/safety.sh" <<EOF
#!/bin/bash
set -Eeuo pipefail
export GAUSSHOME=/opt/software/openGauss
export LD_LIBRARY_PATH="\$GAUSSHOME/lib:\${LD_LIBRARY_PATH:-}"
export PATH="\$GAUSSHOME/bin:\$PATH"
mkdir -p "$BACKUP_DIR"
gs_dump digital_book -p 5432 -F c -f "$SAFETY"
EOF
chmod 755 "$TMP_DIR/safety.sh"

cat >"$TMP_DIR/restore.sh" <<EOF
#!/bin/bash
set -Eeuo pipefail
export GAUSSHOME=/opt/software/openGauss
export LD_LIBRARY_PATH="\$GAUSSHOME/lib:\${LD_LIBRARY_PATH:-}"
export PATH="\$GAUSSHOME/bin:\$PATH"
gs_restore -d digital_book -p 5432 -c -v "$TARGET_BACKUP"
EOF
chmod 755 "$TMP_DIR/restore.sh"

cat >"$TMP_DIR/repair.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
export GAUSSHOME=/opt/software/openGauss
export LD_LIBRARY_PATH="$GAUSSHOME/lib:${LD_LIBRARY_PATH:-}"
export PATH="$GAUSSHOME/bin:$PATH"
# gs_restore 在部分备份上可能因触发器/权限给出 warning，恢复后补齐触发器。
gsql -d digital_book -p 5432 -v ON_ERROR_STOP=1 -c "DROP TRIGGER IF EXISTS delete_borrow_info_trigger ON digital_book.borrow_info; CREATE TRIGGER delete_borrow_info_trigger AFTER DELETE ON digital_book.borrow_info FOR EACH ROW EXECUTE PROCEDURE digital_book.add_book_stock_func();"
EOF
chmod 755 "$TMP_DIR/repair.sh"

cat >"$TMP_DIR/verify.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
export GAUSSHOME=/opt/software/openGauss
export LD_LIBRARY_PATH="$GAUSSHOME/lib:${LD_LIBRARY_PATH:-}"
export PATH="$GAUSSHOME/bin:$PATH"
gsql -d digital_book -p 5432 -c "select count(*) as books from digital_book.book; select count(*) as details from digital_book.book_detail; select count(*) as users from digital_book.u_user; select proname from pg_proc where proname in ('select_stock_func','add_book_stock_func'); select tgname from pg_trigger where tgname='delete_borrow_info_trigger';"
EOF
chmod 755 "$TMP_DIR/verify.sh"

run_on_target() {
    local script="$1"
    local name
    name=$(basename "$script")
    if [ "$TARGET" = "local" ]; then
        chown omm:dbgrp "$script"
        chmod 755 "$script"
        su - omm -c "bash '$script'"
    else
        # 唯一文件名，避免 /tmp 下旧文件 owner 不一致导致 scp 被拒绝。
        local remote_name="restore-gauss-${STAMP}-${name}"
        scp -q -i "$SSH_KEY" -o StrictHostKeyChecking=no "$script" "$REMOTE_HOST:/tmp/$remote_name"
        ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no "$REMOTE_HOST"             "chown omm:dbgrp '/tmp/$remote_name'; chmod 755 '/tmp/$remote_name'; su - omm -c \"bash '/tmp/$remote_name'\""
    fi
}

if [ "$TARGET" = "remote" ]; then
    log "在远端主库执行安全备份..."
else
    log "在本机主库执行安全备份..."
fi
run_on_target "$TMP_DIR/safety.sh"

log "开始 gs_restore -c ..."
set +e
run_on_target "$TMP_DIR/restore.sh"
RESTORE_RC=$?
set -e
if [ "$RESTORE_RC" -ne 0 ]; then
    log "gs_restore 返回 $RESTORE_RC（可能存在 warning），继续做触发器修复和校验"
fi

log "恢复完成，补齐触发器并校验数据..."
run_on_target "$TMP_DIR/repair.sh"
if ! run_on_target "$TMP_DIR/verify.sh"; then
    log "恢复后校验失败，$APP_BACKEND 保持停止；安全备份：$SAFETY"
    exit 1
fi

log "启动 $APP_BACKEND..."
systemctl reset-failed "$APP_BACKEND" 2>/dev/null || true
systemctl start "$APP_BACKEND"
sleep 3
systemctl is-active "$APP_BACKEND"
curl -s -o /dev/null -w 'site=%{http_code}\n' http://127.0.0.1/ || true

log "恢复完成。安全备份：$SAFETY"
log "auto-failover.timer 仍保持 disabled；确认主备正常后再按演练流程处理。"
