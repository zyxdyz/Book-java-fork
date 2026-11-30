#!/usr/bin/env bash
#
# 05-init-reader-db-user.sh
# 作用：在 openGauss 主库创建只读数据库账号 book_reader，并只授予 SELECT 权限。
# 前置：02-init-db.sh 已执行，digital_book 已建好。
# 用法：在 PRIMARY 节点上以 root 执行
#   bash /root/05-init-reader-db-user.sh
#
# 说明：
#   - 应用后端仍然使用 book_app 连接数据库，本账号用于数据库层多用户/只读权限演示；
#   - 密码保存在 /root/.gauss_reader_pwd（600），不要提交到仓库；
#   - 脚本可重复执行：账号已存在时只补授权，不会重置密码。
#
set -Eeuo pipefail

log()  { echo -e "\n===== $* ====="; }
fail() { echo "ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "请用 root 执行"

GAUSSHOME=/opt/software/openGauss
export GAUSSHOME
export PATH="$GAUSSHOME/bin:$PATH"
# 与 02-init-db.sh 一致：不要在脚本级导出 LD_LIBRARY_PATH，调用 gsql 时再单独设置。

DB_NAME=digital_book
READER_USER=book_reader
READER_PWD_FILE=/root/.gauss_reader_pwd

run_gsql_file() {
  local sql_file=$1
  chown omm:dbgrp "$sql_file"
  su - omm -c "export GAUSSHOME='$GAUSSHOME'; export PATH=\$GAUSSHOME/bin:\$PATH; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; gsql -d $DB_NAME -p 5432 -v ON_ERROR_STOP=1 -f '$sql_file'"
}

run_gsql_query() {
  local sql_file=$1
  chown omm:dbgrp "$sql_file"
  su - omm -c "export GAUSSHOME='$GAUSSHOME'; export PATH=\$GAUSSHOME/bin:\$PATH; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; gsql -d $DB_NAME -p 5432 -tA -f '$sql_file'"
}

log "1. 检查 $READER_USER 是否已存在"
printf "SELECT count(*) FROM pg_roles WHERE rolname='%s';\n" "$READER_USER" >/tmp/check_reader.sql
ROLE_COUNT=$(run_gsql_query /tmp/check_reader.sql 2>/dev/null | grep -E '^[[:space:]]*[0-9]+[[:space:]]*$' | head -1 | tr -d '[:space:]')
[ -n "$ROLE_COUNT" ] || fail "无法查询 pg_roles，请确认 openGauss 正常且当前节点是主库"

if [ "$ROLE_COUNT" = "0" ]; then
  log "2. 创建 $READER_USER"
  if [ ! -s "$READER_PWD_FILE" ]; then
    echo "密码要求：至少 8 位，包含大小写字母、数字、特殊字符中的三类；不要包含单引号。"
    read -rsp "设置 $READER_USER 数据库密码: " READER_PWD
    echo
    [ -n "$READER_PWD" ] || fail "$READER_USER 密码为空"
    printf '%s' "$READER_PWD" > "$READER_PWD_FILE"
    chmod 600 "$READER_PWD_FILE"
  fi
  READER_PWD=$(tr -d '\r\n' < "$READER_PWD_FILE")
  [ -n "$READER_PWD" ] || fail "$READER_USER 密码为空"
  READER_PWD_SQL=${READER_PWD//\'/\'\'}

  cat >/tmp/create_reader.sql <<SQL
CREATE USER ${READER_USER} WITH PASSWORD '${READER_PWD_SQL}';
SQL
  chmod 600 /tmp/create_reader.sql
  run_gsql_file /tmp/create_reader.sql
else
  log "2. $READER_USER 已存在，跳过创建（不会重置密码）"
fi

log "3. 授予只读权限"
cat >/tmp/grant_reader.sql <<SQL
GRANT CONNECT ON DATABASE ${DB_NAME} TO ${READER_USER};
GRANT USAGE ON SCHEMA ${DB_NAME} TO ${READER_USER};
GRANT SELECT ON ALL TABLES IN SCHEMA ${DB_NAME} TO ${READER_USER};
SQL
chmod 600 /tmp/grant_reader.sql
run_gsql_file /tmp/grant_reader.sql

log "4. 校验权限（期望 can_select=t, can_insert=f）"
cat >/tmp/check_reader_priv.sql <<SQL
SELECT has_table_privilege('${READER_USER}', '${DB_NAME}.book', 'SELECT') AS can_select,
       has_table_privilege('${READER_USER}', '${DB_NAME}.book', 'INSERT') AS can_insert;
SQL
chown omm:dbgrp /tmp/check_reader_priv.sql
PRIV=$(su - omm -c "export GAUSSHOME='$GAUSSHOME'; export PATH=\$GAUSSHOME/bin:\$PATH; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; gsql -d $DB_NAME -p 5432 -tA -f /tmp/check_reader_priv.sql" 2>/dev/null | tr -d '[:space:]')
echo "can_select|can_insert = ${PRIV:-<empty>}"
if [ "$PRIV" != "t|f" ] && [ "$PRIV" != "true|false" ]; then
  fail "权限校验未通过：$READER_USER 应该只能 SELECT，不能 INSERT"
fi

rm -f /tmp/check_reader.sql /tmp/create_reader.sql /tmp/grant_reader.sql /tmp/check_reader_priv.sql
chmod 600 "$READER_PWD_FILE" 2>/dev/null || true

log "完成"
echo "$READER_USER 已创建/授权：只能读取 ${DB_NAME}，不能增删改。"
echo "手动验证命令见 docs/数据库多用户与权限映射.md；密码保存在 $READER_PWD_FILE。"
