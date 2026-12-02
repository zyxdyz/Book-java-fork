#!/usr/bin/env bash
#
# 03-install-app.sh
# 作用：安装 JDK/Nginx，部署 war + 前端 dist，配置 systemd 与 Nginx，启动并验证
# 前置：
#   - 02-init-db.sh 已执行
#   - /opt/book-app/digital-book-service.war 已上传
#   - /opt/book-web.tar.gz 已上传（前端 dist，已排除 .map，BASE_URL 为空）
# 用法：root 登录 ECS 后执行
#   bash /root/03-install-app.sh
#
set -Eeuo pipefail

log()  { echo -e "\n===== $* ====="; }
fail() { echo "ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "请用 root 执行"

APP_PWD_FILE=/root/.gauss_app_pwd
[ -s "$APP_PWD_FILE" ] || fail "缺少 $APP_PWD_FILE"
APP_PWD=$(tr -d '\r\n' < "$APP_PWD_FILE")
[ -n "$APP_PWD" ] || fail "book_app 密码为空"

[ -f /opt/book-app/digital-book-service.war ] || fail "缺少 /opt/book-app/digital-book-service.war"
[ -f /opt/book-web.tar.gz ] || fail "缺少 /opt/book-web.tar.gz"

log "1. 安装 JDK 11 和 Nginx"
dnf install -y java-11-openjdk-headless nginx || fail "JDK/Nginx 安装失败"
java -version 2>&1 | head -2
nginx -v 2>&1

log "2. 创建运行用户和目录"
getent group bookapp >/dev/null || groupadd -r bookapp
id bookapp >/dev/null 2>&1 || useradd -r -g bookapp -d /opt/book-app -s /sbin/nologin bookapp
mkdir -p /opt/book-app/uploads /opt/book-app/backup /opt/book-app/bin /opt/book-web
chown -R bookapp:bookapp /opt/book-app

# gs_dump 包装脚本：只给子进程设置 openGauss 环境，避免污染 Java 进程
getent group dbgrp >/dev/null || groupadd dbgrp
usermod -aG dbgrp bookapp
if [ -d /opt/software/openGauss ]; then
  chmod g+x /opt/software/openGauss
fi
cat >/opt/book-app/bin/gs_dump.sh <<'EOF'
#!/bin/bash
export GAUSSHOME=/opt/software/openGauss
export LD_LIBRARY_PATH="$GAUSSHOME/lib:${LD_LIBRARY_PATH:-}"
export PATH="$GAUSSHOME/bin:$PATH"
exec "$GAUSSHOME/bin/gs_dump" "$@"
EOF
chown bookapp:bookapp /opt/book-app/bin/gs_dump.sh
chmod 750 /opt/book-app/bin/gs_dump.sh

log "3. 解压前端"
tar -xzf /opt/book-web.tar.gz -C /opt/book-web
rm -f /opt/book-web.tar.gz
chown -R nginx:nginx /opt/book-web

log "4. 写后端环境变量"
cat >/etc/book-app.env <<EOF
SPRING_PROFILES_ACTIVE=gauss
BOOK_DB_URL=jdbc:postgresql://127.0.0.1:5432/digital_book?currentSchema=digital_book
BOOK_DB_USERNAME=book_app
BOOK_DB_PASSWORD="${APP_PWD}"
BOOK_UPLOAD_DIR=/opt/book-app/uploads
BOOK_BACKUP_DIR=/opt/book-app/backup
BOOK_GAUSS_DUMP=/opt/book-app/bin/gs_dump.sh
EOF
chmod 600 /etc/book-app.env

log "5. systemd 服务"
cat >/etc/systemd/system/book-backend.service <<'EOF'
[Unit]
Description=Digital Book Backend (openGauss)
After=network.target

[Service]
Type=simple
User=bookapp
Group=bookapp
WorkingDirectory=/opt/book-app
EnvironmentFile=/etc/book-app.env
ExecStart=/usr/bin/java -Xms256m -Xmx640m -jar /opt/book-app/digital-book-service.war --server.address=127.0.0.1 --server.port=8088
SuccessExitStatus=143
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable book-backend
systemctl restart book-backend

log "6. 等待后端 8088"
READY=0
for i in $(seq 1 40); do
  if ! systemctl is-active --quiet book-backend; then
    break
  fi
  CODE=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8088/book/user/login/check || true)
  if [ "$CODE" = "200" ]; then
    READY=1
    break
  fi
  sleep 2
done
if [ "$READY" != "1" ]; then
  echo "后端未就绪，最近日志："
  journalctl -u book-backend -n 80 --no-pager || true
  fail "book-backend 启动失败"
fi
echo "backend 8088 OK"

log "7. Nginx 配置"
# 禁用可能的默认 server，避免和我们的 80 端口冲突
if [ -f /etc/nginx/conf.d/default.conf ]; then
  mv /etc/nginx/conf.d/default.conf /etc/nginx/conf.d/default.conf.bak
fi

cat >/etc/nginx/conf.d/book.conf <<'EOF'
server {
    listen 80;
    server_name _;

    root /opt/book-web;
    index index.html;
    client_max_body_size 20m;

    gzip on;
    gzip_min_length 1024;
    gzip_types text/plain text/css application/json application/javascript application/xml image/svg+xml;

    location / {
        try_files $uri $uri/ /index.html;
    }

    location ~ ^/(book|borrow|detail|dashboard|system)(/|$) {
        proxy_pass http://127.0.0.1:8088;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location /static/ {
        proxy_pass http://127.0.0.1:8088;
        proxy_set_header Host $host;
    }
}
EOF

# 系统默认 server 也用了 server_name _，会与本项目冲突；改掉默认名称
if grep -qE '^[[:space:]]*server_name[[:space:]]+_;' /etc/nginx/nginx.conf; then
  sed -i '0,/server_name  _;/s//server_name  default.invalid;/' /etc/nginx/nginx.conf
fi

nginx -t
systemctl enable --now nginx
systemctl reload nginx

log "8. 本机验证"
echo -n "backend /book/user/login/check -> "
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8088/book/user/login/check
echo -n "nginx / -> "
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1/
echo -n "nginx /api.config.json -> "
curl -s http://127.0.0.1/api.config.json; echo

log "完成"
echo "后端：systemctl status book-backend"
echo "前端：http://<ECS公网IP>/ （需在华为云安全组放行 80）"
echo "数据库密码在 /etc/book-app.env，权限 600；不要提交到仓库。"
