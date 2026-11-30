# ECS 部署脚本（原生 openGauss 7.0.0 极简版）

适用于 Huawei Cloud EulerOS 3.0（兼容 openEuler 24.03 LTS SP1）/ 2C4G 及以上。

## 脚本顺序

| 脚本 | 作用 |
| --- | --- |
| `01-install-opengauss.sh` | 系统准备、安装依赖、下载并安装 openGauss 7.0.0、基础验证 |
| `02-init-db.sh` | 创建 `book_app`/`digital_book`、导入表结构和演示数据、授权 |
| `03-install-app.sh` | 安装 JDK/Nginx、部署 war 和前端、配置 systemd 与 Nginx |
| `04-install-ha-demo.sh` | 安装网站内 HA 演练脚本与最小 sudo 权限（仅课程演示） |
| `07-install-auto-failover.sh` | 安装自动升主检查脚本 + systemd timer（默认不启用） |
| `auto-failover.sh` | 自动升主检查逻辑（由 timer 调用） |
| `auto-failover.service` | systemd oneshot 服务 |
| `auto-failover.timer` | 每 5 秒触发一次检查的 timer |
| `ha-demo-init.sh` | 演练后把 `.197` 恢复为 Primary、`.237` 恢复为 Standby |

## 标准流程

### 1. 安装 openGauss

root 登录 ECS 后执行：

```bash
curl -fsSL https://raw.githubusercontent.com/LongLongMorty/Book-java/main/deploy/ecs/01-install-opengauss.sh -o /root/01-install-opengauss.sh
bash /root/01-install-opengauss.sh
```

执行中会提示输入 `omm` 数据库密码。完成后应看到：

```text
db_state : Normal
```

### 2. 建库、建账号、导入数据

```bash
curl -fsSL https://raw.githubusercontent.com/LongLongMorty/Book-java/main/deploy/ecs/02-init-db.sh -o /root/02-init-db.sh
bash /root/02-init-db.sh
```

会提示输入 `book_app` 数据库密码，并写入 `/root/.gauss_app_pwd`（600）。完成后核对：

```text
book=24  book_detail=24  u_user=8  borrow_info=16  user_log=34
```

### 2.2 已有库升级：库存检查函数

如果数据库已经初始化过，部署新版后端前先在 PRIMARY 执行：

```bash
scp deploy/ecs/06-stock-function.sql root@192.168.0.197:/root/
ssh root@192.168.0.197 'su - omm -c "export GAUSSHOME=/opt/software/openGauss; export LD_LIBRARY_PATH=\$GAUSSHOME/lib:\$LD_LIBRARY_PATH; export PATH=\$GAUSSHOME/bin:\$PATH; gsql -d digital_book -p 5432 -v ON_ERROR_STOP=1 -f /root/06-stock-function.sql"'
```

该函数由借书接口调用，必须先于 war 部署。说明见
[`docs/触发器与存储过程.md`](../../docs/触发器与存储过程.md)。

### 3. 本地构建并上传

在本地仓库执行：

```bash
cd book-java
mvn clean package -DskipTests

cd ../book-vue
npm run build
```

上传 war：

```bash
scp book-java/target/digital-book-service.war root@<ECS_IP>:/opt/book-app/
```

前端排除 `.map` 后打包上传：

```bash
tar -czf book-web.tar.gz --exclude='*.map' -C book-vue/dist .
scp book-web.tar.gz root@<ECS_IP>:/opt/
```

确认 `book-vue/dist/api.config.json` 为：

```json
{"BASE_URL": ""}
```

如果本地 `book-java/uploads/` 里有演示封面，首次部署时一并上传，否则详情页会 404：

```bash
scp -r book-java/uploads/static root@<ECS_IP>:/opt/book-app/uploads/
ssh root@<ECS_IP> 'chown -R bookapp:bookapp /opt/book-app/uploads'
```

### 4. 部署后端与 Nginx

```bash
curl -fsSL https://raw.githubusercontent.com/LongLongMorty/Book-java/main/deploy/ecs/03-install-app.sh -o /root/03-install-app.sh
bash /root/03-install-app.sh
```

完成后：

```bash
systemctl status book-backend --no-pager
systemctl status nginx --no-pager
curl -s http://127.0.0.1/book/user/login/check
```

浏览器访问 `http://<ECS_IP>/`，账号 `admin / 123456`。

## 网站内高可用演练

仅用于课程演示，不是生产级 HA。完整说明见
[`docs/ECS高斯部署计划.md` 第 13 节](../../docs/ECS高斯部署计划.md)。

### 安装

在应用服务器 `192.168.0.237` 上，root 执行：

```bash
scp deploy/ecs/ha-demo.sh root@192.168.0.237:/root/ha-demo.sh
scp deploy/ecs/04-install-ha-demo.sh root@192.168.0.237:/root/04-install-ha-demo.sh
ssh root@192.168.0.237 'bash /root/04-install-ha-demo.sh /root/ha-demo.sh'
```

脚本只允许 `bookapp` 通过 sudo 执行：

```text
/opt/book-app/bin/ha-demo.sh status
/opt/book-app/bin/ha-demo.sh preflight
/opt/book-app/bin/ha-demo.sh failover
```

日志在 `/opt/book-app/ha-demo/failover.log`。

### 多主机 JDBC

HA 演示时 `/etc/book-app.env` 必须使用多主机 URL：

```text
BOOK_DB_URL=jdbc:postgresql://192.168.0.197:5432,192.168.0.237:5432/digital_book?currentSchema=digital_book&targetServerType=master&connectTimeout=3
```

不要同时把官方 `postgresql-42.2.16.jar` 和华为 DWS 驱动打进 WAR，否则可能出现
`Invalid or unsupported by client SCRAM mechanisms`。当前 `book-java/pom.xml`
已移除官方 pgjdbc，只保留 `huaweicloud-dws-jdbc`。

### 页面

管理员登录后进入「系统管理 → 高可用演练」，URL：

```text
http://<ECS_PUBLIC_IP>/#/sys/ha
```

点击「模拟主库故障」并输入 `FAILOVER`，会真实停止主库 `.197`，再让 `.237` 执行
`gs_ctl failover`。网站公网 IP 不变，后端不重启。

### 恢复初始主备

页面不提供重置按钮。演练后推荐直接执行初始化脚本：

```bash
scp deploy/ecs/ha-demo-init.sh root@192.168.0.237:/opt/book-app/bin/ha-demo-init.sh
ssh root@192.168.0.237 'chmod 700 /opt/book-app/bin/ha-demo-init.sh; /opt/book-app/bin/ha-demo-init.sh'
```

脚本会：

1. 先把 `.237` 当前主库 `gs_dump` 到 `/home/omm/pre-init-*.sql`；
2. 停止 `.237`；
3. 启动 `.197` 旧主库；
4. 清空 `.237` 数据目录，从 `.197` 做 `gs_basebackup`；
5. 配置 `.237` 为 standby 并启动；
6. 等待复制 100%，清理演练日志。

也可以手工按以下顺序恢复，避免双主：

1. `.237` 当前主库先 `gs_dump` 安全备份；
2. 停止 `.237` gaussdb；
3. 启动 `.197` gaussdb（切换前的主库）；
4. `.237` 清空数据目录，从 `.197` 做 `gs_basebackup`；
5. 配置 `.237` 为 standby 并启动；
6. 确认 `.197` Primary、`.237` Standby、`sync_percent=100%`。

> 不要在 `.237` 仍是主库时直接启动 `.197` 的 gaussdb，否则会形成双主。

## 后台自动升主 timer（可选，默认不启用）

自动升主是课程演示方案，不是生产级 HA。安装前必须确认 `.237` 是 Standby、
`db_state=Normal`、复制 `sync_percent=100%`，且 `.197` 是健康 Primary。

在 `.237` 上以 root 安装：

```bash
scp deploy/ecs/auto-failover.sh root@192.168.0.237:/root/
scp deploy/ecs/auto-failover.service root@192.168.0.237:/root/
scp deploy/ecs/auto-failover.timer root@192.168.0.237:/root/
scp deploy/ecs/07-install-auto-failover.sh root@192.168.0.237:/root/
ssh root@192.168.0.237 'bash /root/07-install-auto-failover.sh /root'
```

安装脚本会停用已有 timer/service、创建 `auto-failover.disabled`，**不会启用 timer**。先看只读状态：

```bash
/opt/book-app/bin/auto-failover.sh status
```

维护窗口内确认主备正常后再启用：

```bash
systemctl enable --now auto-failover.timer
tail -f /opt/book-app/ha-demo/auto-failover.log
```

演练结束后立即停用并恢复初始主备：

```bash
systemctl disable --now auto-failover.timer
touch /opt/book-app/ha-demo/auto-failover.disabled
# 再用 ha-demo-init.sh 恢复 .197 Primary / .237 Standby
rm -f /opt/book-app/ha-demo/auto-failover.disabled
```

安全检查：与 `ha-demo.sh` 共用锁；远端 SSH 不通但 5432 仍开放时不升主；连续 3 次
失败且最近 30 秒内有过 `Normal + sync 100% + peer Normal` 健康记录才切换；failover 前再次复核远端；失败后有 60 秒冷却。完整说明见
[`docs/主备自动切换.md`](../../docs/主备自动切换.md)。

## 备份与恢复

应用内“立即备份”现在支持 Gauss：后端通过 `BOOK_GAUSS_DUMP=/opt/book-app/bin/gs_dump.sh` 调用 `gs_dump`，生成 `.sql`，列表/下载/删除沿用原界面。`02` 会把 schema、表、序列、函数所有权转给 `book_app`，`03` 会创建 `gs_dump` 包装脚本。恢复仍在服务器用 `gs_restore`。服务器侧定时备份：

```bash
mkdir -p /opt/book-backup
cp deploy/ecs/backup-gauss.sh /opt/book-backup/backup.sh
chown omm:dbgrp /opt/book-backup/backup.sh
chmod 755 /opt/book-backup/backup.sh
su - omm -c /opt/book-backup/backup.sh
```

每天凌晨 **2:00** 自动备份，保留最近 **7 天**（脚本内 `find ... -mtime +7 -delete`）：

```cron
0 2 * * * omm /opt/book-backup/backup.sh >>/opt/book-backup/backup.log 2>&1
```

恢复（先停后端，再用 `omm` 执行）：

```bash
systemctl stop book-backend
su - omm -c 'export GAUSSHOME=/opt/software/openGauss; export LD_LIBRARY_PATH=$GAUSSHOME/lib:$LD_LIBRARY_PATH; export PATH=$GAUSSHOME/bin:$PATH; gs_restore -d digital_book -p 5432 -c /opt/book-backup/digital_book_YYYY-MM-DD_HHMMSS.dump'
systemctl start book-backend
```

## 安全加固

- 安全组 22 只对管理员 IP `/32` 开放；不要再用 `0.0.0.0/0`。
- 删除 TCP 3389；Linux 不需要 RDP。
- 80/443 可以对公网开放；5432/8088 不要对公网开放。
- 后端 8088 只监听 `127.0.0.1`，由 Nginx 反代。
- HSS 开启登录防护/暴力破解阻断；收到“尝试暴力破解”告警先查 `/var/log/secure` 和 `lastb`。
- 后续建议改成 SSH 密钥 + 普通 sudo 用户，关闭 root 密码登录。

## 注意事项

- 华为云安全组放行 80；22 只对管理员 IP 开放。
- 所有密码只放 `/etc/book-app.env`（600）或本地 `密码.md`，不要提交到仓库。
- 2C4G 内存紧张时，按 `docs/ECS高斯部署计划.md` 降低 `shared_buffers` / JVM `-Xmx`。
- 若 `01` 的 `install.sh` 返回非 0，但 `gs_ctl query` 显示 `db_state : Normal`，通常是极简版最后导入示例 SQL 的已知段错误，可继续执行 `02`。
- 应用内“系统备份”已支持 Gauss：后端通过 `BOOK_GAUSS_DUMP` 调用 `gs_dump`；恢复仍使用服务器侧 `gs_restore`。
