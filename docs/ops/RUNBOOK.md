# Luna Blog 运维手册

生产环境：<https://furinaluna.top> · 后台：<https://myadmin.furinaluna.top/admin/>（或 SSH 隧道）
子站 FurinaIndex：<https://cli.furinaluna.top> · 服务器：`43.143.72.12`（Ubuntu 24.04）

> 本文只描述**当前形态**（Docker Compose + edge 入口）。历史宿主机部署（nix nginx + systemd + 宿主机 MySQL）已废弃，回滚请用镜像 tag。

---

## 0. 拓扑

```
公网 80/443
   └─ edge (nginx:1.27-alpine)          # 按域名分发，唯一对外入口
        ├─ furinaluna.top / www        → web:80
        ├─ myadmin.furinaluna.top      → web:80
        └─ cli.furinaluna.top          → index-web:80

web (静态站点 + 后台，listen 80；本机 127.0.0.1:8080 供隧道)
   └─ /api/*  → api:3000
api (Koa)
   └─ db:3306 (mysql:8.0, 卷 mysql-data)

FurinaIndex（独立项目 / 独立库）
index-web (nginx) → index-api:7345 → index-db:3306 (卷 deploy_index-mysql-data)
```

- 网络：`luna-blog_luna`（博客内部）、`edge-net`（`edge` / `web` / `index-web` 互通）
- 目录：`/var/www/luna-blog/`
  | 路径 | 说明 |
  | --- | --- |
  | `docker-compose.yml` | 博客栈（与仓库 `deploy/docker-compose.yml` 手工同步） |
  | `compose.env` | compose 插值：`MYSQL_ROOT_PASSWORD`、`DB_*` |
  | `api.env` | 后端环境：`SITE_URL`、`CORS_ORIGINS`、`JWT_SECRET` 等 |
  | `images.env` | 当前镜像 tag（`API_IMAGE` / `WEB_IMAGE`） |
  | `edge/nginx.conf` | edge 容器配置（挂载为 `/etc/nginx/nginx.conf`） |
  | `secrets/` | `letsencrypt/`、`index-db-password`（750，root:luna-blog） |
  | `data/uploads/` | 上传文件（含 `live2d/furina/`） |
  | `data/certbot/` | ACME webroot |
  | `backups/` | 每日备份 |
  | `src/` | 仓库检出，**api/web 镜像的构建上下文**，也是运维脚本入口 |
  | `index-src/` | FurinaIndex 仓库检出 |

---

## 1. 日常发布

### 1.1 博客（CI，推荐）

```bash
git push        # 改 blog-web / blog-admin / blog-server / docker / deploy 都会触发
```

GitHub Actions `deploy-docker`：构建 → 推 `ghcr.io/furinaluna/luna-blog-{api,web}:<日期-时间-run>` → SSH 到服务器执行 `docker-release.sh <tag>`（写 `images.env` → 拉镜像（本地已有则跳过）→ `up -d api web` → 健康检查 60s）→ 失败自动回滚上一组 tag。

```bash
# 服务器上确认
sudo docker compose -f /var/www/luna-blog/docker-compose.yml \
  --env-file /var/www/luna-blog/compose.env --env-file /var/www/luna-blog/images.env ps
curl -s https://furinaluna.top/api/health
```

### 1.2 手动切换镜像 tag

```bash
cd /var/www/luna-blog
sudo bash src/deploy/ops/docker-release.sh 20261203-0654-32
sudo docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' | grep luna-blog
```

### 1.3 只改配置

优先在后台（站点配置）改。必须改服务器 env 时：

```bash
cd /var/www/luna-blog
sudo vim api.env                       # 改完

# 注意：compose 需要显式带 env-file；直接 compose 会因 cwd=/ 找不到文件
sudo docker compose -f /var/www/luna-blog/docker-compose.yml \
  --env-file /var/www/luna-blog/compose.env --env-file /var/www/luna-blog/images.env \
  up -d api
```

### 1.4 改 compose / edge 配置

```bash
cd /var/www/luna-blog
sudo vim edge/nginx.conf
sudo docker exec luna-blog-edge-1 nginx -t && sudo docker exec luna-blog-edge-1 nginx -s reload
# 改 docker-compose.yml 后
sudo docker compose -f docker-compose.yml --env-file compose.env --env-file images.env up -d
```

### 1.5 服务器本地全量重建（改了 src/ 里的 Dockerfile 等）

```bash
sudo bash /var/www/luna-blog/src/deploy/ops/docker-deploy.sh            # 构建 + 启动
sudo bash /var/www/luna-blog/src/deploy/ops/docker-deploy.sh --no-build # 只重启
```

### 1.6 FurinaIndex（cli 子站）

```bash
cd /var/www/luna-blog/index-src
sudo git pull        # 脚本里已改用 sudo -u deploy git，避免 dubious ownership
sudo bash deploy/ops/deploy-index.sh
# 脚本：git 拉到最新 → compose build → up -d → POST /api/user/current 探活（200/401 都算活）
```

---

## 2. 回滚

```bash
cd /var/www/luna-blog
sudo grep WEB_IMAGE images.env                 # 看当前 tag
sudo bash src/deploy/ops/docker-release.sh <上一个 tag>
```

- 镜像保留策略：服务器上建议保留最近 2–3 个 tag（旧 tag 定时清理可省磁盘）。
- 代码回滚：`git revert <commit> && git push`，让 CI 重新构建（不要手工改服务器上的源码）。

---

## 3. HTTPS 与证书

- 证书：`/var/www/luna-blog/secrets/letsencrypt/live/furinaluna.top/`，SAN 覆盖 `furinaluna.top`、`www`、`myadmin`、`cli`，Let's Encrypt 90 天。
- 续期：`luna-blog-certbot.timer` 每日 04:10 执行 `https-cert.sh --renew`（**webroot** 方式，不停容器），成功后 `docker exec luna-blog-edge-1 nginx -s reload`。
- 手动：

```bash
sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh          # 证书不存在则签发，存在则续期
sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh --renew  # 仅续期（timer 用的就是它）
```

- 增删域名：改 `https-cert.sh` 里的 `DOMAINS`（或 `LUNA_CERT_DOMAINS` 覆盖）后执行签发命令，`--expand` 会自动扩充 SAN。
- **云防火墙**：腾讯云轻量控制台的「防火墙」必须放行 `22/80/443`，与 `ufw` 是两套；443 没放行时 `https://` 会超时而 `http://` 正常。

---

## 4. 备份与恢复

- 每日 03:30：`backup-docker.sh` → `backups/db-<时间>.sql.gz`、`uploads-<时间>.tar.gz`、`SHA256SUMS`；保留 7 天 + 4 周。
- uploads 目录自上次备份后没有新文件时，脚本用**硬链接**复用上一份 `uploads-*.tar.gz`（`ls -l` 里 links=2），不再每次重打 ~300MB；`SHA256SUMS` 仍逐份记录。
- 手动：

```bash
sudo bash /var/www/luna-blog/src/deploy/ops/backup-docker.sh
ls -lh /var/www/luna-blog/backups | tail
```

- 恢复数据库（会覆盖！先确认库名）：

```bash
cd /var/www/luna-blog
sudo gunzip -c backups/db-<时间>.sql.gz | sudo docker exec -i luna-blog-db-1 sh -c \
  'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" luna_blog'
```

- 恢复上传：

```bash
sudo tar -xzf /var/www/luna-blog/backups/uploads-<时间>.tar.gz -C /var/www/luna-blog/data/uploads
sudo chown -R luna-blog:luna-blog /var/www/luna-blog/data/uploads
```

- 建议每季度做一次演练：恢复到临时库 `luna_blog_restore` 并核对表数与文章数。

---

## 5. 健康检查与日志

- `luna-blog-healthcheck-docker.timer` 每分钟执行 `healthcheck-docker.sh`：探 `http://127.0.0.1:8080/api/health`（**必须走 8080**，80 已被 edge 301 到 https），连续 3 次失败重建 `api` + `web`。
- 日志：

```bash
sudo docker logs --tail 100 -f luna-blog-api-1
sudo docker logs --tail 100 luna-blog-edge-1
sudo docker logs --tail 100 luna-blog-web-1        # nginx 访问/错误日志
journalctl -u luna-blog-healthcheck-docker -n 50   # timer 输出
sudo docker exec luna-blog-db-1 sh -c 'mysqladmin -uroot -p"$MYSQL_ROOT_PASSWORD" status'
```

- 容器日志已做轮转：`deploy/docker-compose.yml` 里四个服务都配了 `json-file` + `max-size: 10m` + `max-file: 3`（每个容器最多约 30MB，超出自动丢弃最旧的）。要改直接改 compose 再 `up -d`。
- edge 访问日志格式：`IP - host [时间] "方法 路径 HTTP/2.0" 状态码 字节数 "-" "UA"`，三个站点靠 host 列区分；容器重建后旧日志不保留。

- 后台「访客日志」页（`/admin/visitor-log`）读的是 `visit` 表，不依赖 nginx 日志：
  - 每次前端路由切换 `POST /api/visit` 写一行（`ip_hash` = `sha256(JWT_SECRET|IP)` 前 64 位、`path`、`user_agent`、`referer`）。
  - 页面展示：总量 / 今日 PV·UV、近 N 天趋势（PV 柱 + UV 点）、近 7 天热门路径、最近访问分页（可按路径筛选）。
  - 接口：`GET /api/admin/visits?days=14&limit=20&offset=0&keyword=/article`（需管理员 token；只有 `myadmin` 域名或隧道可达）。
  - 保留期由 `api.env` 的 `VISIT_RETENTION_DAYS` 控制（当前 3650 天），过期记录每天最多清理一次。

- 磁盘/内存巡检：

```bash
df -h /; free -m; sudo docker system df
sudo docker image prune -af --filter 'until=168h'   # 清理一周前的旧镜像
```

---

## 6. 常见故障速查

| 现象 | 排查 |
| --- | --- |
| 访问 https 超时、http 正常 | 云防火墙未放行 443（控制台「防火墙」加规则） |
| 301 死循环 | edge 上游写错（必须是 `web:80`、`index-web:80`），或 web 容器仍在跑旧配置 |
| 502 Bad Gateway | 对应容器未起/不健康：`docker ps`、`docker logs <容器>`；`index-web` 未起只影响 cli |
| 后台 403 | 只允许 `myadmin` 域名 / 隧道 `127.0.0.1:8080`；公网主域 `/admin/` 是故意 403 |
| 上传 403 | `data/uploads` 属主必须是 `luna-blog:luna-blog`，目录 755、文件 644 |
| 发布卡住或 `denied` | GHCR 新包传播延迟；`docker-release.sh` 已重试 + 跳过本地已有 tag，可稍后重跑 |
| 证书签发失败 | 检查 80 是否被占用（edge 必须在线）、`data/certbot` 权限；`--dry-run` 先验证 |
| 健康检查反复重启容器 | 探针地址被 301（必须 `:8080`）；或 api 启动失败看 `docker logs` |
| DB 连接失败 | `compose.env` / `api.env` 密码不一致；`docker logs luna-blog-db-1` |
| cli 404/504 | `deploy-index-web-1` 未起；`cd index-src && sudo bash deploy/ops/deploy-index.sh` |

---

## 7. 安全与账号

- `ufw`：仅 22/80/443；SSH 仅密钥登录。
- 后台入口：`https://myadmin.furinaluna.top/admin/` 或隧道
  `ssh -N -L 8080:127.0.0.1:8080 ubuntu@43.143.72.12` → `http://127.0.0.1:8080/admin/`。
- `secrets/` 权限 750（root:luna-blog），证书和数据库口令都在这里；不要提交到仓库。
- 管理员首次登录强制改密；密码改动会使旧 token 失效（`tokenVersion`）。
- 评论/留言如无人工审核精力，建议在后台开启审核开关。

---

## 8. 备案与 SEO

- 页脚渲染 `icp`（`赣ICP备2026033390号-1`，链接工信部）与可选 `policeRecord`（公安联网备案号，后台「页脚」填写，留空不显示；填了自动加警徽与 `beian.mps.gov.cn` 查询链接）。
- 机器可读入口：`/robots.txt`（放行主流 AI 爬虫）、`/sitemap.xml`（静态页 + 文章 + 封面图）、`/llms.txt`、`/md/<文章ID>`、`<link rel="alternate" type="text/markdown">`。
- 纯 CSR 站点：搜索引擎/LLM 不执行 JS 时以 `llms.txt` + `/md/` 为准；若要做 SSR/预渲染再单独立项。

---

## 9. 运维脚本速查

| 脚本（`src/deploy/ops/`） | 作用 |
| --- | --- |
| `docker-release.sh <tag>` | 切换镜像 tag（拉取 → up → 健康检查 → 失败回滚） |
| `docker-deploy.sh [--no-build]` | 服务器本地构建并启动整套服务 |
| `server-build.sh <tag>` | CI 实际调用：解包 → 先切源码 → 构建 → 校验镜像配置 → 切换 → 健康检查 → 失败回滚 |
| `backup-docker.sh` | 备份 MySQL + uploads + SHA256SUMS（uploads 未变时硬链接复用） |
| `docker-prune.sh` | 回收 7 天未用的镜像/构建缓存/停止容器（周日 04:30 的 timer 调用） |
| `healthcheck-docker.sh` | timer 每分钟探活，失败重建 api/web |
| `https-cert.sh [--renew]` | 签发 / 续期证书（webroot），reload edge |

定时任务（`systemctl list-timers 'luna-*'`）：

| timer | 频率 | 作用 |
| --- | --- | --- |
| `luna-blog-healthcheck-docker.timer` | 每分钟 | api/web 探活与自愈 |
| `luna-blog-backup-docker.timer` | 每日 03:30 | MySQL + uploads 备份与清理 |
| `luna-blog-certbot.timer` | 每日 04:10 | 证书续期 |
| `luna-blog-docker-prune.timer` | 每周日 04:30 | Docker 空间回收 |
| `luna-index-autodeploy.timer` | 每 2 分钟 | FurinaIndex 跟随 origin/main 自动发布 |

FurinaIndex：`index-src/deploy/ops/deploy-index.sh`（拉代码 → 构建 → 启动 → 探活）。

- **部署通知（可选）**：把兼容 webhook 的 URL 写进 `/var/www/luna-blog/secrets/signal-webhook`（首行，600 权限），`autodeploy-index.sh` 成功/失败后会用 `{"message": "..."}` POST 一条；没配置就静默跳过。
- **服务器上源码包构建的坑**：compose 的 build context 是 `./src`，所以必须先 `mv src.new src` 再 `docker build`；`server-build.sh` 已按此顺序并额外校验镜像内的 nginx 配置，改脚本时不要调换顺序。

---

## 10. 变更记录

| 日期 | 变更 |
| --- | --- |
| 2026-11-26 | 首次部署（宿主机 nginx + systemd，已废弃） |
| 2026-11-27 | 迁移 Docker Compose；GHCR + Actions 自动发布 |
| 2026-12-03 | 启用 HTTPS；新增 edge 入口与 `myadmin`/`cli` 域名；FurinaIndex 独立库与容器 |
| 2026-12-10 | SPA 未知路径返回真 404；发布流水线改为服务器本地构建并修正「旧代码打新 tag」的顺序 bug；后台 Element Plus 按需引入 + 上传图片压缩 + PV 5 分钟去重；Docker 周清理与备份硬链接 |
