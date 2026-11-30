# ECS + openGauss 部署计划

> 目标：在华为云 ECS（Huawei Cloud EulerOS 3.0，2 vCPU / 4 GiB / 40 GiB，4 Mbit/s）上原生安装 openGauss 7.0.0 LTS，部署图书管理系统；MySQL 继续保留在本地，不删除现有 MySQL 配置。

## 1. 结论

可行，推荐“ECS 原生 openGauss 7.0.0 极简版 + 同机 Nginx + Spring Boot”的单机方案。

- Huawei Cloud EulerOS 3.0 与 openEuler 24.03 LTS SP1 兼容。
- openGauss 7.0.0 LTS 官方提供 openEuler 24.03 x86_64 极简版安装包，不需要 Docker。
- 2C4G 是 openGauss 的最低配置线，能跑，但必须限制数据库和 JVM 内存，并准备 2 GiB swap 兜底。
- 本地已用 openGauss 7.0.0 容器完成冒烟：登录、分页、检索、借阅/归还、详情级联删除、仪表盘、Spring Session 全部通过；同一套 SQL 可直接复用到 ECS。

## 2. 关键调研结果

| 项目 | 结论 |
| --- | --- |
| ECS 系统 | Huawei Cloud EulerOS 3.0，兼容 openEuler 24.03 LTS SP1 |
| openGauss 版本 | 7.0.0 LTS，支持 openEuler 24.03 LTS |
| 安装包 | `openGauss-Server-7.0.0-openEuler24.03-x86_64.tar.bz2`，约 94.9 MB |
| 下载地址 | `https://opengauss.obs.cn-south-1.myhuaweicloud.com/7.0.0/openEuler24.03/x86/openGauss-Server-7.0.0-openEuler24.03-x86_64.tar.bz2` |
| 安装方式 | 极简版 `simpleInstall/install.sh -w '<密码>' -p 5432`，单机、无 OM/cgroup |
| 数据目录 | `$GAUSSHOME/data/single_node` |
| JDBC | 已用 PostgreSQL JDBC 42.2.16 连 openGauss 7.0 验证通过；若 ECS 认证失败，备选 `password_encryption_type=0` 或华为 DWS 驱动 |
| 应用备份 | Gauss 下应用内 `mysqldump` 备份不可用，改用 `gs_dump`，代码已给出明确提示 |

## 3. 方案对比

### 方案 A：原生 openGauss 7.0.0 极简版（推荐）

- 优点：少一层 Docker；2C4G 内存开销最小；直接 systemd/`gs_ctl` 管理；备份用 `gs_dump` 最顺。
- 缺点：依赖 HCE 3.0 与 openEuler 24.03 的库兼容性；首次安装要调内核参数和认证配置。
- 适用：当前这台 2C4G ECS。

### 方案 B：ECS 上 Docker 运行 `opengauss/opengauss-server:latest`

- 优点：镜像自带运行库，和本地已验证环境一致；装坏了删容器重来，恢复快。
- 缺点：多一层 Docker；`--privileged`；2C4G 下内存更紧；数据卷和端口要额外管理。
- 适用：方案 A 出现库依赖/启动问题时作为兜底。

### 方案 C：华为云 GaussDB 托管实例

- 优点：免运维、备份/监控完善。
- 缺点：成本明显高于 2C4G ECS，不适合本次课程演示预算。
- 结论：不推荐，除非老师明确要求“云数据库服务”。

## 4. 部署拓扑

```text
Internet
  │  80/443
  ▼
ECS 安全组
  │
  ▼
Nginx :80
  ├─ /                 -> /opt/book-web（Vue dist，history fallback）
  └─ /book /borrow /detail /dashboard /system /static
                         -> 127.0.0.1:8088（Spring Boot）
                               └─ 127.0.0.1:5432（openGauss，仅本机）
```

- 8088、5432 不对公网开放。
- 前端 `api.config.json` 的 `BASE_URL` 设为 `""`，走同源请求，避免 CORS 和 mixed content。
- 上传文件默认在 `/opt/book-app/uploads`，由后端 `/static/**` 提供，Nginx 可反代或直接 alias。

## 5. 2C4G 资源预算与调参

### 5.1 内存预算

| 组件 | 预算 |
| --- | --- |
| openGauss `max_process_memory` | 2 GB |
| openGauss `shared_buffers` | 512 MB（紧张时降到 256 MB） |
| Java 后端 | `-Xms256m -Xmx640m` |
| OS + Nginx + SSH | 约 400–600 MB |
| swap | 2 GB，`vm.swappiness=10` |

总内存约 3.1–3.3 GB，留约 0.7–0.9 GB 余量；swap 只做兜底，不用于压测。

### 5.2 openGauss 关键参数

```conf
listen_addresses = '127.0.0.1'
port = 5432
max_connections = 50
shared_buffers = 512MB
max_process_memory = 2GB
work_mem = 4MB
maintenance_work_mem = 128MB
wal_buffers = 16MB
effective_cache_size = 1GB
password_encryption_type = 1
```

用 `gs_guc set -D $GAUSSHOME/data/single_node -c "参数=值"` 修改，最后 `gs_ctl restart`。若启动报内存不足，依次降 `shared_buffers` 到 256MB、`max_process_memory` 到 1536MB、JVM 到 512m。

### 5.3 磁盘

- 系统与软件约 10–12 GB。
- openGauss 数据、WAL、日志先按 5 GB 预留。
- war、前端 dist、上传文件、备份按 10 GB 预留。
- 40 GB 系统盘够用；日志和备份设置保留天数，避免撑满。

## 6. 实施步骤

### 6.1 ECS 预检

```bash
cat /etc/os-release
free -h
df -h /
ss -lntp
java -version
nginx -v
```

确认：系统为 HCE 3.0、内存 4 GiB、根分区 ≥ 35 GiB、80/8088/5432 未被占用。

### 6.2 系统准备（root）

```bash
# 安装用户和目录
groupadd dbgrp
useradd -g dbgrp -m -s /bin/bash omm
mkdir -p /opt/software/openGauss
chown -R omm:dbgrp /opt/software/openGauss

# 内核参数
cat >>/etc/sysctl.conf <<'EOF'
kernel.sem = 250 85000 250 330
kernel.shmmax = 4294967296
kernel.shmall = 1048576
vm.swappiness = 10
fs.file-max = 6815744
EOF
sysctl -p

# RemoveIPC
sed -i 's/^#\?RemoveIPC=.*/RemoveIPC=no/' /etc/systemd/logind.conf
systemctl daemon-reload
systemctl restart systemd-logind

# SELinux / firewalld（安全组负责公网边界）
setenforce 0 || true
sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config
systemctl stop firewalld 2>/dev/null || true
systemctl disable firewalld 2>/dev/null || true

# 文件句柄
cat >>/etc/security/limits.conf <<'EOF'
omm soft nofile 65536
omm hard nofile 65536
omm soft nproc 65536
omm hard nproc 65536
EOF

# 2 GiB swap 兜底
fallocate -l 2G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo '/swapfile none swap sw 0 0' >>/etc/fstab
```

### 6.3 安装 openGauss 7.0.0 极简版

```bash
su - omm
cd /opt/software/openGauss
wget https://opengauss.obs.cn-south-1.myhuaweicloud.com/7.0.0/openEuler24.03/x86/openGauss-Server-7.0.0-openEuler24.03-x86_64.tar.bz2
tar -jxvf openGauss-Server-7.0.0-openEuler24.03-x86_64.tar.bz2
cd simpleInstall
sh install.sh -w '<DB_PASSWORD>' -p 5432
source ~/.bashrc
```

验证：

```bash
gs_ctl query -D $GAUSSHOME/data/single_node
gsql -d postgres -p 5432 -c 'select version();'
```

### 6.4 调参与认证

```bash
gs_guc set -D $GAUSSHOME/data/single_node -c "listen_addresses='127.0.0.1'"
gs_guc set -D $GAUSSHOME/data/single_node -c "max_connections=50"
gs_guc set -D $GAUSSHOME/data/single_node -c "shared_buffers=512MB"
gs_guc set -D $GAUSSHOME/data/single_node -c "max_process_memory=2GB"
gs_guc set -D $GAUSSHOME/data/single_node -c "work_mem=4MB"
gs_guc set -D $GAUSSHOME/data/single_node -c "maintenance_work_mem=128MB"
gs_guc set -D $GAUSSHOME/data/single_node -c "wal_buffers=16MB"
gs_guc set -D $GAUSSHOME/data/single_node -c "effective_cache_size=1GB"
gs_ctl restart -D $GAUSSHOME/data/single_node -Z single_node
```

`pg_hba.conf` 至少保留本机 TCP 密码认证：

```conf
host all all 127.0.0.1/32 sha256
```

若 PostgreSQL JDBC 连接报认证错误，再评估 `password_encryption_type=0`（md5，仅本机）或改用华为 DWS 驱动；不要为了省事把 `pg_hba.conf` 改成公网 trust。

### 6.5 建库、建用户、导入数据

```bash
su - omm
gsql -d postgres -p 5432 -c "CREATE USER book_app WITH PASSWORD '<APP_PASSWORD>';"
gsql -d postgres -p 5432 -c "CREATE DATABASE digital_book WITH ENCODING='UTF8' DBCOMPATIBILITY='PG' OWNER book_app;"

cd /opt/book-app/sql
gsql -d digital_book -p 5432 <<'SQL'
SET ROLE book_app;
\i book-gauss-init.sql
\i book-gauss-data.sql
SQL
```

验证：

```bash
gsql -d digital_book -p 5432 -c "select 'book',count(*) from book union all select 'borrow',count(*) from borrow_info union all select 'user',count(*) from u_user union all select 'log',count(*) from user_log;"
```

预期：`book=24`、`borrow_info=16`、`u_user=8`、`user_log=34`。

### 6.6 本地构建并上传

在 Windows 本地构建（避免占用 ECS 2C4G 内存）：

```powershell
cd E:\Downloads\图书管理系统\图书管理系统\book-java
mvn clean package -DskipTests

cd ..\book-vue
npm run build
```

上传：

- `book-java/target/digital-book-service.war` → `/opt/book-app/`
- `book-vue/dist/*` → `/opt/book-web/`（排除 `*.map`）
- `book-java/book-gauss-init.sql`、`book-java/book-gauss-data.sql` → `/opt/book-app/sql/`
- `book-vue/dist/api.config.json` 改为 `{"BASE_URL": ""}`

> 前端 `dist` 当前约 17.7 MB，其中 13.3 MB 是 `.map` 调试文件，必须排除；实际上传约 4.4 MB。4 Mbit/s 下首屏理想约 9 秒，Nginx gzip 后会更短。

### 6.7 安装 JDK/Nginx，配置 systemd

```bash
dnf install -y java-11-openjdk-headless nginx tar bzip2
useradd -r -d /opt/book-app -s /sbin/nologin bookapp || true
mkdir -p /opt/book-app/uploads /opt/book-web /opt/book-app/backup
chown -R bookapp:bookapp /opt/book-app
chown -R nginx:nginx /opt/book-web   # 以实际 nginx 用户为准

cat >/etc/book-app.env <<'EOF'
SPRING_PROFILES_ACTIVE=gauss
BOOK_DB_URL=jdbc:postgresql://127.0.0.1:5432/digital_book?currentSchema=digital_book
BOOK_DB_USERNAME=book_app
BOOK_DB_PASSWORD=<APP_PASSWORD>
BOOK_UPLOAD_DIR=/opt/book-app/uploads
BOOK_BACKUP_DIR=/opt/book-app/backup
EOF
chmod 600 /etc/book-app.env
```

`/etc/systemd/system/book-backend.service`：

```ini
[Unit]
Description=Digital Book Backend (openGauss)
After=network.target

[Service]
Type=simple
User=bookapp
Group=bookapp
WorkingDirectory=/opt/book-app
EnvironmentFile=/etc/book-app.env
ExecStart=/usr/bin/java -Xms256m -Xmx640m -jar /opt/book-app/digital-book-service.war --server.port=8088
SuccessExitStatus=143
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
```

```bash
systemctl daemon-reload
systemctl enable --now book-backend
systemctl status book-backend --no-pager
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8088/book/user/login/check
```

### 6.8 Nginx 配置

`/etc/nginx/conf.d/book.conf`：

```nginx
server {
    listen 80;
    server_name _;

    root /opt/book-web;
    index index.html;
    client_max_body_size 20m;

    gzip on;
    gzip_types text/plain text/css application/json application/javascript application/xml image/svg+xml;

    location / {
        try_files $uri $uri/ /index.html;
    }

    location ~ ^/(book|borrow|detail|dashboard|system)/ {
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
```

```bash
nginx -t
systemctl enable --now nginx
systemctl reload nginx
```

### 6.9 安全组

| 端口 | 来源 | 用途 |
| --- | --- | --- |
| 22 | 你的公网 IP | SSH |
| 80 | 0.0.0.0/0 | HTTP 演示 |
| 443 | 0.0.0.0/0 | 有域名/证书时 |
| 8088 | 不开放 | 仅本机 |
| 5432 | 不开放 | 仅本机 |

## 7. 验收清单

- [ ] `curl http://<公网IP>/` 返回前端页面。
- [ ] `admin / 123456` 登录成功。
- [ ] 书籍列表第 1、2 页正常，总数 24。
- [ ] 按书名/作者检索正常。
- [ ] 借阅列表总数 16。
- [ ] 借书后库存减 1，归还后库存加 1（数据库触发器）。
- [ ] 新增书 → 新增详情 → 删除书，详情级联删除。
- [ ] 仪表盘 KPI：书 24、库存 62、借阅 16、用户 8；趋势 14 天、Top 8。
- [ ] 登录后刷新页面仍保持会话（Spring Session 落库）。
- [ ] 上传封面后 `/static/...` 可访问。
- [ ] 重启 ECS 后 `book-backend`、`nginx`、openGauss 都能自动/手动恢复。

## 8. 备份与回滚

### 8.1 数据库备份

```bash
mkdir -p /opt/book-backup
su - omm -c "gs_dump -d digital_book -p 5432 -F c -f /opt/book-backup/digital_book_$(date +%F).dump"
```

建议 cron 每天凌晨执行，保留 7 天。应用内“系统备份”在 Gauss profile 下会提示改用数据库自带工具，不要点。

### 8.2 回滚

- MySQL 8088 与本地数据保持不动；ECS 出问题不影响本地演示。
- 若原生 openGauss 启动失败且短时间修不好，改用 Docker 兜底：

```bash
docker run -d --name book-gauss \
  --privileged=true --shm-size=2g \
  -e GS_PASSWORD='<DB_PASSWORD>' \
  -p 127.0.0.1:5433:5432 \
  -v /opt/book-gauss-data:/var/lib/opengauss/data \
  opengauss/opengauss-server:latest
```

后端改用 `BOOK_DB_URL=jdbc:postgresql://127.0.0.1:5433/digital_book?currentSchema=digital_book`。

## 9. 风险与对策

| 风险 | 对策 |
| --- | --- |
| 4 GiB 内存不足 / OOM | 按第 5 节调参；2 GiB swap；JVM 640m；监控 `free -h`、`dmesg -T | grep -i oom` |
| HCE 3.0 与 openGauss 包库不兼容 | 先按方案 A；失败立刻切方案 B Docker |
| JDBC 认证失败 | 保留 pgjdbc 42.2.16；必要时 `password_encryption_type=0` 或华为 DWS 驱动 |
| 4 Mbit/s 首屏慢 | Nginx gzip、静态缓存；压缩图片；必要时升级带宽 |
| 40 GB 磁盘被日志/备份撑满 | 日志轮转；备份保留 7 天；`df -h` 巡检 |
| 数据库被公网扫描 | 5432 只监听 127.0.0.1；安全组不开放；pg_hba 不做公网 trust |
| 应用备份误操作 | Gauss 下应用内备份已拦截；统一走 `gs_dump` |

## 10. 待确认

1. 采用方案 A（原生极简版，推荐）还是方案 B（Docker 兜底）？
2. ECS 公网 IP 和 SSH 方式；如果方便，我直接按本计划执行；不方便则按本文档逐条执行。
3. 是否有域名/HTTPS 需求；没有则先用 `http://<公网IP>/` 演示。
4. ECS 是否已预装 JDK 11 和 Nginx；预检命令会给出结果。

> 安全约定：数据库密码、应用账号密码只放 `/etc/book-app.env`（600）和部署时输入，不写进仓库、不贴在聊天记录里。

## 11. 实际部署记录（2026-11-29）

ECS 公网 IP 与登录信息见本地未跟踪的 `密码.md`，本文不记录密码和公网地址。

### 11.1 实际结果

| 项目 | 结果 |
| --- | --- |
| 系统 | Huawei Cloud EulerOS 3.0 (x86_64) |
| 规格 | 2 vCPU / 3.7 GiB 可用内存 / 40 GiB 系统盘 / 2 GiB swap |
| openGauss | 7.0.0 build 2397a86f，`/opt/software/openGauss/data/single_node`，监听 `127.0.0.1:5432` |
| 数据库 | `digital_book`，owner `book_app`，schema `digital_book` |
| 数据量 | book 24、book_detail 24、u_user 8、user_role 8、role_privilege 3、borrow_info 16、user_log 34 |
| 后端 | systemd `book-backend`，`/opt/book-app/digital-book-service.war`，`127.0.0.1:8088` |
| 前端 | `/opt/book-web`，Nginx 80 反代，`BASE_URL=""` |
| 公网验收 | 首页 200、登录 200、仪表盘 200、书籍分页 total=24、借阅 total=16 |
| 浏览器验收 | 书籍列表、数据大屏均正常渲染；数据大屏 KPI 24/62/16/8 |
| 内存占用 | gaussdb 约 1.0 GB、Java 约 330 MB、Nginx 约 26 MB；`free` 可用约 2.1 GB |

应用内“立即备份”已改为 Gauss 可用：后端通过 `/opt/book-app/bin/gs_dump.sh` 调用 `gs_dump`，生成 plain SQL；`02` 将 schema/表/序列/函数所有权转给 `book_app`，`03` 创建包装脚本。恢复仍在服务器侧用 `gs_restore`，避免应用账号缺少 DDL 权限。

### 11.2 实际踩到的坑与处理

1. **`libopenblas.so.0` 缺失**：HCE 3.0 的 openGauss 极简版依赖 openblas，`gaussdb -V` 会报错，`install.sh` 段错误。执行 `dnf install -y openblas` 后解决；`01-install-opengauss.sh` 已加入该依赖。
2. **系统 `curl` 被 openGauss 旧 `libcurl` 顶掉**：在导出 `LD_LIBRARY_PATH=$GAUSSHOME/lib` 后，`curl` 报 `undefined symbol: curl_easy_header`。下载 SQL 时改用 `env -u LD_LIBRARY_PATH curl`；`02-init-db.sh` 已修正。
3. **`install.sh` 最后返回 139**：数据库已 `db_state : Normal`，段错误发生在极简版最后导入示例 SQL 的阶段。`01-install-opengauss.sh` 现在把非 0 返回视为警告，并以 `gs_ctl query` 的 `db_state` 为准。
4. **`gsql -f` 输出带 `total time`**：脚本里用 `tail -1` 取计数会拿到 `total time`，已改为匹配纯数字行。
5. **Nginx 默认 server 冲突**：`/etc/nginx/nginx.conf` 自带 `server_name _;`，与项目 `book.conf` 冲突；已将默认块改为 `server_name default.invalid;`，`03-install-app.sh` 已加入该清理。
6. **`ulimit -n 1000000` 超过 hard limit**：极简版写入 `/home/omm/.bashrc` 的值过大，启动时提示 `Operation not permitted`；脚本已改为 65535。

### 11.3 当前运维入口

```bash
systemctl status book-backend --no-pager
systemctl status nginx --no-pager
su - omm -c 'export GAUSSHOME=/opt/software/openGauss; export LD_LIBRARY_PATH=$GAUSSHOME/lib:$LD_LIBRARY_PATH; export PATH=$GAUSSHOME/bin:$PATH; gs_ctl query -D $GAUSSHOME/data/single_node'
```

备份：

```bash
su - omm -c "gs_dump -d digital_book -p 5432 -F c -f /opt/book-backup/digital_book_$(date +%F).dump"
```

浏览器访问 `http://<ECS_PUBLIC_IP>/`，演示账号 `admin / 123456`。

## 12. 主备 + failover 演练记录（2026-11-29）

### 12.1 当前拓扑

```text
主库 ECS：<PRIMARY_PRIVATE_IP>（原 192.168.0.237）
备库 ECS：<STANDBY_PRIVATE_IP>（192.168.0.197）
同 VPC/subnet，Huawei Cloud EulerOS 3.0，openGauss 7.0.0
主库数据目录：/opt/software/openGauss/data/single_node
```

端口：

```text
5432  data
5433  replication
5434  heartbeat
```

### 12.2 实际演练结果

1. 主库写入标记数据 `HA-TEST-001`。
2. 备库 `gs_ctl query` 确认 `local_role: Standby`、`db_state: Normal`、`sync_percent: 100%`。
3. 主库执行 `gs_ctl stop -D $GAUSSHOME/data/single_node -m fast`。
4. 备库执行：

```bash
gs_ctl failover -D $GAUSSHOME/data/single_node
gs_ctl query -D $GAUSSHOME/data/single_node
```

确认备库变为 `local_role: Primary`、`db_state: Normal`。

5. 业务终端从原主库 ECS 用 `gsql` 连接新主库 `<STANDBY_PRIVATE_IP>:5432`，用 `book_app` 执行：

```sql
SELECT * FROM digital_book.book WHERE isbn = 'HA-TEST-001';
INSERT INTO digital_book.book(book_name, book_author, isbn, stock)
VALUES ('ha-after', 'tester', 'HA-AFTER-001', 1);
```

查询到切换前数据，插入成功，书 id=58。

6. 网站后端重新指向新主库后，公网首页 200，`admin` 登录 200，仪表盘正常；馆藏变为 26（新增两条测试数据）。

### 12.3 关键坑：openGauss 7.0 禁止初始用户远程连接

直接用 `omm` 做备库 walreceiver 连接主库会报：

```text
FATAL: Forbid remote connection with initial user.
```

`gs_basebackup` 用 `omm` 远程连接也会报同样错误。处理方式：

1. 主库创建非初始用户 `repl_user`（`SYSADMIN`），用于 `gs_basebackup`：

```sql
CREATE USER repl_user WITH PASSWORD '<REPL_PASSWORD>' SYSADMIN;
```

2. 备库到主库建立 SSH 隧道：

```text
备库 127.0.0.1:15432 -> 主库 127.0.0.1:5432
备库 127.0.0.1:15433 -> 主库 127.0.0.1:5433
备库 127.0.0.1:15434 -> 主库 127.0.0.1:5434
```

3. 备库 `replconninfo1` 指向隧道：

```text
remotehost=127.0.0.1 remoteport=15433 remoteheartbeatport=15434 remoteservice=15432
```

这样主库看到的是本地连接，允许 `omm`；备库 walreceiver 使用 `omm`，内部维护也正常。SSH 隧道用 systemd 服务 `gauss-tunnel.service` 保持。

> 这是手工极简版主备的兼容性绕行方案，不是生产级 HA；生产环境应使用 openGauss 企业版 CM/OM 或三节点 DCM/DCF，并配置 VIP/ELB。

### 12.4 当前状态

- 备库 `192.168.0.197` 已升为新主库；
- 原主库 `192.168.0.237` 的 gaussdb 已停止；
- 原主库 ECS 上的 `book-backend` 已改为连接 `192.168.0.197:5432`，网站继续可访问；
- 原 `/etc/book-app.env` 已备份为 `/etc/book-app.env.bak`；
- 备库上的 `gauss-tunnel.service` 仍保留，指向原主库的 SSH 隧道；
- 旧主恢复为备库需要重新做 basebackup/反向隧道，本次未做。

> 以上是 2026-11-29 19:00 左右的历史状态。2026-11-29 20:30 已完成网站内演练并恢复到初始主备：`.197` 为主库、`.237` 为备库，复制 100%。当前操作见第 13 节。

## 13. 网站内高可用演练（2026-11-29）

### 13.1 页面入口

管理员登录后进入：

```text
系统管理 → 高可用演练
```

页面 URL：`http://<ECS_PUBLIC_IP>/#/sys/ha`

页面显示：

- `192.168.0.237`：应用服务器 + 备库；
- `192.168.0.197`：主库；
- 流复制进度、角色、`db_state`、SSH 可达性；
- 切换步骤时间线和实时命令日志。

点击「模拟主库故障」并输入 `FAILOVER` 后，服务器真实执行：

```text
SSH 到 192.168.0.197
  → gs_ctl stop -D /opt/software/openGauss/data/single_node -m fast

192.168.0.237
  → gs_ctl failover -D /opt/software/openGauss/data/single_node
  → 等待 local_role = Primary
  → book_app 在事务内 INSERT + ROLLBACK
```

### 13.2 关键实现

#### 多主机 JDBC

`/etc/book-app.env`：

```text
BOOK_DB_URL=jdbc:postgresql://192.168.0.197:5432,192.168.0.237:5432/digital_book?currentSchema=digital_book&targetServerType=master&connectTimeout=3
```

`targetServerType=master` 让驱动跳过备库；主库故障后自动尝试第二台。实测：

```text
jdbc:postgresql://192.168.0.237:5432,192.168.0.197:5432/...&targetServerType=master
→ CONNECTED in 246ms recovery=false
```

#### 驱动冲突

WAR 里不要同时放官方 `postgresql-42.2.16.jar` 和 `huaweicloud-dws-jdbc-8.1.3.100.jar`。两者都提供 `org.postgresql.Driver`，加载顺序不稳定时官方驱动会报：

```text
Invalid or unsupported by client SCRAM mechanisms
```

`book-java/pom.xml` 已移除官方 `org.postgresql:postgresql`，只保留华为 DWS 驱动；WAR 中只有：

```text
WEB-INF/lib/huaweicloud-dws-jdbc-8.1.3.100.jar
```

#### Session

`application-gauss.yml` 设置：

```yaml
spring:
  session:
    store-type: none
```

单实例使用 Tomcat 内存 Session，避免切换瞬间每个请求去查 `spring_session` 表。后端不重启时管理员会话保持；后端一旦重启需要重新登录。

#### 服务器侧脚本与 sudo

- 脚本：`deploy/ecs/ha-demo.sh` → `/opt/book-app/bin/ha-demo.sh`（root:root 700）；
- 只允许 `bookapp` 通过 sudo 执行三条固定命令：
  - `status`
  - `preflight`
  - `failover`
- 日志：`/opt/book-app/ha-demo/failover.log`；
- 安装脚本：`deploy/ecs/04-install-ha-demo.sh`。

### 13.3 部署步骤

```bash
# 在 .237 上，root
scp deploy/ecs/ha-demo.sh root@192.168.0.237:/root/ha-demo.sh
scp deploy/ecs/04-install-ha-demo.sh root@192.168.0.237:/root/04-install-ha-demo.sh
ssh root@192.168.0.237 'bash /root/04-install-ha-demo.sh /root/ha-demo.sh'
```

前端构建：

```bash
cd book-vue
NODE_OPTIONS=--openssl-legacy-provider npm run build
# 确认 dist/api.config.json 为 {"BASE_URL": ""}
tar -czf book-web.tar.gz --exclude='*.map' -C dist .
```

后端构建（本机 Maven 使用 JDK 11）：

```bash
cd book-java
JAVA_HOME=/path/to/jdk-11 mvn -DskipTests package
```

### 13.4 实际演练结果

切换前：

```text
.237: local_role=Standby, db_state=Normal
.197: local_role=Primary, peer_role=Standby, state=Streaming, sync_percent=100%
```

点击页面按钮后日志：

```text
STEP 1/4: stop primary database on 192.168.0.197
  gs_ctl stopped ... server stopped
STEP 2/4: promote local standby with gs_ctl failover
  failover completed
local database is Primary / Normal
STEP 3/4: read/write probe as book_app (transaction rollback)
  INSERT 0 1
  ROLLBACK
READ_WRITE_OK
RESULT=SUCCESS
```

切换后：

```text
.237: local_role=Primary, db_state=Normal
.197: 停止（SSH 仍可达）
```

页面显示 `已完成切换`；公网首页 200、admin 登录 200、仪表盘 `bookTotal=26`；`book-backend` PID 未变。

实测从点击到 `RESULT=SUCCESS` 约 5.4 秒。

### 13.5 恢复到初始主备（手工）

本次没有做页面上的“一键重置”，但提供了服务器侧初始化脚本，演练后可直接把环境恢复为
`.197` Primary / `.237` Standby。

```bash
scp deploy/ecs/ha-demo-init.sh root@192.168.0.237:/opt/book-app/bin/ha-demo-init.sh
ssh root@192.168.0.237 'chmod 700 /opt/book-app/bin/ha-demo-init.sh; /opt/book-app/bin/ha-demo-init.sh'
```

脚本会先把 `.237` 当前主库 `gs_dump` 到 `/home/omm/pre-init-*.sql`，再停止 `.237`、
启动 `.197` 旧主库、清空 `.237` 并从 `.197` 做 `gs_basebackup`，最后以 standby 启动
`.237`，等待复制 100%，并清空演练日志。

手工恢复顺序（脚本不可用时）：

1. 在 `.237` 当前主库做 `gs_dump` 安全备份；
2. 停止 `.237` 的 gaussdb；
3. 启动 `.197` 的 gaussdb（它保留切换前的数据）；
4. 在 `.237` 清空数据目录，从 `.197` 做 `gs_basebackup`；
5. 配置 `.237` 的 `listen_addresses` 和 `replconninfo1`，以 `-M standby` 启动；
6. 确认 `.197` Primary、`.237` Standby、`sync_percent=100%`；
7. 页面状态恢复为 `mode=normal`，按钮重新可用。

> 不要在两台 gaussdb 都运行时直接启动另一台为主库；先停当前主库，再启动旧主库。

### 13.6 限制

- 这是数据库主备演练，不是整台 ECS 宕机演练；
- 没有 CM/DCF、Keepalived、VIP、ELB；另有一套**默认不启用**的 systemd timer
  自动升主（见 13.7），但仍是课程演示级方案，不是生产级 HA；
- 页面接口具备“停止数据库”能力，仅管理员可用，仅用于课程演示；
- 当前 session 在内存中，后端重启会退出登录。

### 13.7 自动升主 timer（可选，默认不启用）

在 13.1～13.5 的手工演练之外，仓库增加了：

- `deploy/ecs/auto-failover.sh`：每 5 秒检查 `.237` 本地角色和 `.197` 远端状态；
- `deploy/ecs/auto-failover.service`：systemd oneshot；
- `deploy/ecs/auto-failover.timer`：5 秒定时器；
- `deploy/ecs/07-install-auto-failover.sh`：安装脚本。

安全策略：

- 安装脚本会停用已有 timer/service，创建 `auto-failover.disabled`，**不会 enable/start timer**；
- 远端仍是健康 Primary 时绝不升主；
- 远端 SSH 不通但 5432 仍开放时不升主（避免 SSH 故障导致双主）；
- 连续 3 次检测到远端数据库停止/不可达，且本地最近一次健康检查为
  `Normal + sync_percent=100%`，才执行 `gs_ctl failover`；
- 主库消失后本地可能出现 `Standby + Need repair`，脚本允许该状态，但只在
  最近 30 秒内有过 `Normal + sync 100% + peer Normal` 健康记录时才升主；
- 与 `ha-demo.sh` 共用 `/var/lock/ha-demo.lock`；
- 可通过 `/opt/book-app/ha-demo/auto-failover.disabled` 紧急停用。

完整安装、演练、恢复步骤见
[`docs/主备自动切换.md`](主备自动切换.md)。演练结束后必须停用 timer 并用
`ha-demo-init.sh` 恢复 `.197` Primary / `.237` Standby，避免双主。
