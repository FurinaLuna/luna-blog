# Luna Blog 运维手册（RUNBOOK）

> 适用环境：Ubuntu 24.04 / 2 核 4GB / 公网 `43.143.72.12` / 备案进行中（暂用纯 HTTP）。
> 本手册里的路径、账号、变量名与 `deploy/ops/*.sh`、`deploy/systemd/*`、`deploy/nginx/*` 一一对应。
> 标注 **待验证** 的条目表示：仓库里无法 100% 确认线上实际值，操作前先在服务器上核对。
>
> **2026-11-27 起，生产形态已切换为 Docker Compose（见第 0 章）。**
> 第 1–11 章保留为「迁移前的宿主机部署」说明（legacy），用于回滚参考与故障对照；日常操作请以第 0 章为准。

---

## 0. 当前生产形态：Docker Compose

### 0.1 栈结构

```
浏览器 ──HTTP:80──> [web 容器 nginx] ──/api──> [api 容器 koa:3000] ──> [db 容器 mysql:8.0]
                        │
                        └─ 静态站点 /usr/share/nginx/html/web
                           后台     /usr/share/nginx/html/admin（仅内网）
```

- Compose 项目目录：服务器 `/var/www/luna-blog/`（`docker-compose.yml` + `compose.env` + `api.env` + `images.env`）
- 服务：`web`（nginx:alpine，发布 `80:80` 与 `127.0.0.1:8080:80`）、`api`（node:22-alpine，仅内网 3000）、`db`（mysql:8.0，仅内网 3306）
- 数据卷：`db` 用命名卷 `mysql-data`；`uploads` 用宿主目录 `/var/www/luna-blog/data/uploads`（bind mount，`/data/uploads`）
- 源码：`/var/www/luna-blog/src`（**不是 git 仓库**，由 `git archive` 解包而来，供镜像构建用）

### 0.2 日常发布（CI/CD，推荐）

```bash
git push            # 命中 paths 过滤即触发 .github/workflows/deploy-docker.yml
```

工作流：`buildx` 构建 `ghcr.io/furinaluna/luna-blog-{api,web}:<日期-运行号>` 与 `:latest` → SSH 到服务器执行
`docker-release.sh <tag>`（写 `images.env` → `docker compose pull` → `up -d api web` → 轮询 `/api/health` 60s，
失败自动回滚到上一组 tag）。

- 查看：<https://github.com/FurinaLuna/luna-blog/actions/workflows/deploy-docker.yml>
- 首次跑通前服务器用的是本地镜像 tag `*:local`，`images.env` 由首次 CI 部署写入。

### 0.3 手动操作（服务器）

```bash
cd /var/www/luna-blog

# 状态 / 日志
sudo docker compose --env-file compose.env --env-file images.env ps
sudo docker compose --env-file compose.env --env-file images.env logs -f --tail=100 api
sudo docker compose --env-file compose.env --env-file images.env logs -f --tail=100 web

# 手动切某个镜像 tag（等价于 CI 的 deploy 步骤）
sudo bash src/deploy/ops/docker-release.sh 20261127-1250-12

# 只重启，不换 tag
sudo docker compose --env-file compose.env --env-file images.env restart api web

# 停 / 起整栈
sudo docker compose --env-file compose.env --env-file images.env down
sudo docker compose --env-file compose.env --env-file images.env up -d
```

### 0.4 回滚

镜像按 tag 保存在 GHCR，`images.env` 记录当前一组：

```bash
sudo cat /var/www/luna-blog/images.env        # API_IMAGE / WEB_IMAGE 当前 tag
sudo cp /var/www/luna-blog/images.env /var/www/luna-blog/images.env.bak
# 改成上一组 tag 后
sudo docker compose --env-file compose.env --env-file images.env up -d api web
```

> `docker-release.sh` 失败时会自动把 `images.env` 还原成上一组，不需要手工回滚。
> 若 GHCR 不可用，可临时把 `API_IMAGE`/`WEB_IMAGE` 指回服务器本地的 `luna-blog-api:local` / `luna-blog-web:local`。

### 0.5 备份与恢复

```bash
# 手动备份（容器内 mysqldump + uploads tar + SHA256SUMS）
sudo bash /var/www/luna-blog/src/deploy/ops/backup-docker.sh

# 产物
sudo ls -lh /var/www/luna-blog/backups | tail

# 恢复数据库（示例：把备份灌回 db 容器）
sudo zcat /var/www/luna-blog/backups/db-<时间>.sql.gz \
  | sudo docker compose --env-file compose.env --env-file images.env exec -T db \
      sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" luna_blog'

# 恢复上传目录
sudo tar xzf /var/www/luna-blog/backups/uploads-<时间>.tar.gz -C /var/www/luna-blog/data/
```

> 宿主目录权限：`/var/www/luna-blog/data/uploads` 必须 `755`、文件 `644`（容器内 nginx 以 uid 101 读）；
> `api` 容器用 `APP_UID/APP_GID`（默认 999/987，即宿主 `luna-blog`）运行，保证新上传文件可被读。

### 0.6 后台访问（仅内网）

```bash
# 本机执行：把服务器 127.0.0.1:8080 映射到本机 8080
ssh -L 8080:127.0.0.1:8080 ubuntu@43.143.72.12
# 浏览器打开
http://127.0.0.1:8080/admin/
```

Nginx 里 `/admin/` 与 `/api/admin/` 仅允许 `127.0.0.1`、`::1`、`172.16.0.0/12`（SSH 隧道经 docker 网关）。

### 0.7 健康检查与排障

```bash
curl -fsS http://43.143.72.12/api/health
sudo docker compose --env-file compose.env --env-file images.env ps
sudo docker inspect --format '{{.State.Health.Status}}' $(sudo docker compose --env-file compose.env --env-file images.env ps -q api)
sudo docker stats --no-stream
df -h /   # 镜像与卷都在 /var/lib/docker
```

### 0.8 访问统计（PV/UV）保留期与历史回填

`blog-server/src/modules/visit/visit.service.js` 会在每次 `POST /api/visit` 后异步清理过期记录，保留天数由环境变量 `VISIT_RETENTION_DAYS` 控制（默认 90，范围 1–36500）。

> **坑**：历史回填的数据时间戳是旧站真实日期（2024-01 起跨约 946 天），如果保留期还是默认 90 天，第一条真实访问就会把回填行整批删掉，前端“总访问量/总访客”看起来像被重置。生产 `api.env` 必须显式设大：

```ini
# /var/www/luna-blog/api.env
VISIT_RETENTION_DAYS=3650
```

改完重建 api 容器生效：`sudo docker compose -f docker-compose.yml --env-file compose.env up -d api`，再用 `sudo docker compose ... exec -T api printenv VISIT_RETENTION_DAYS` 复核。

回填旧站历史（3405 PV / 1893 UV，公式与旧站迁移脚本一致）：

```bash
CF="-f /var/www/luna-blog/docker-compose.yml --env-file /var/www/luna-blog/compose.env"
cat > /tmp/seed-visit.sql <<'SQL'
SET SESSION cte_max_recursion_depth = 5000;
INSERT INTO visit (ip_hash, path, user_agent, referer, created_at, updated_at)
WITH RECURSIVE seq(n) AS (
  SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 3405
)
SELECT LEFT(SHA2(CONCAT('legacy-', LEAST(n, 1893)), 256), 12), '/', 'legacy-import', '',
       DATE_ADD('2024-01-01 06:40:00', INTERVAL 400 * (n - 1) MINUTE),
       DATE_ADD('2024-01-01 06:40:00', INTERVAL 400 * (n - 1) MINUTE)
FROM seq;
SQL
sudo docker compose $CF exec -T db sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD" luna_blog' < /tmp/seed-visit.sql
```

统计接口有 60 秒缓存，回填后等一分钟再刷新，或触发一次真实访问。

### 0.9 迁移前宿主机形态（legacy，仅回滚参考）

宿主 `nginx` + `systemd luna-blog` + 宿主 MySQL 已 `disable --now`，配置仍在：
`/etc/nginx/sites-enabled/luna-blog`、`/etc/systemd/system/luna-blog.service`、`apt mysql-server`。
如需紧急回到旧形态：`sudo systemctl enable --now nginx luna-blog mysql`（同时 `docker compose down` 释放 80 端口）。

### 0.10 SEO / GEO 机器可读入口

线上由 `blog-server/src/modules/seo/seo.routes.js` 提供，经 `docker/nginx.conf` 反代到 `app-api`：

| 路径 | 作用 |
| --- | --- |
| `/robots.txt` | 允许抓取，定向放行 GPTBot / ClaudeBot / PerplexityBot / Google-Extended / CCBot 等 AI 爬虫，禁止 `/admin/`、`/api/admin/` |
| `/sitemap.xml` | 静态页 + 已发布文章（含封面 `image:image`），提交各搜索引擎 |
| `/llms.txt` | 站点信息、栏目、最近 50 篇文章清单（供 AI 助手读取） |
| `/md/<id>` | 单篇 Markdown 全文（HTML 之外的机器可读版本） |

前端在页面 `<head>` 内同时输出 TDK、OG/Twitter、canonical、JSON-LD（`BlogPosting` / `BreadcrumbList` / `WebSite+SearchAction` / `ProfilePage`）与 `link rel="alternate" type="text/markdown"`。

抽查：

```bash
curl -sI http://<域名或IP>/llms.txt      # text/plain
curl -s  http://<域名或IP>/md/19         # text/markdown
curl -s  http://<域名或IP>/robots.txt | head -20
```

> 纯前端渲染（SPA）不执行 JS 的爬虫只能看到空壳，所以 AI 爬虫侧以 `/llms.txt` + `/md/<id>` 为准；如需让搜索引擎直接读到正文，再考虑预渲染（当前未启用）。

---

### 0.11 Live2D 桌宠（前端）

- 模型文件（`.moc3` + 贴图，约 17MB）**不放仓库**：`.gitignore` 忽略了 `blog-web/public/live2d/`，线上静态文件放在服务器的 `data/uploads/live2d/furina/`，对外地址是 `/uploads/live2d/furina/furina.model3.json`。
- 后台入口：站点配置 → 桌宠 → 启用桌宠 / 模型地址 / 显示大小 / 手机端显示。默认关闭，手机端默认关闭。
- 前端懒加载：首屏空闲约 2 秒后才 `import("oh-my-live2d")` 并拉取模型；`/uploads` 长缓存，第二次访问不会再下载 16MB。
- 临时关闭：后台把「启用桌宠」关掉并保存即可，不需要重新发布。
- 换模型：把新模型文件覆盖到 `data/uploads/live2d/furina/`（目录 755、文件 644、属主 `luna-blog`），保持 `furina.model3.json` 这个入口文件名不变。
- 访客拖动：前台允许拖动（后台「桌宠」tab 的「允许拖动」可关）。位置只存在访客浏览器 `localStorage['luna-pet-pos']`，不落库，清缓存即复位；后台改「默认停靠」只影响没拖过的访客。
- 定制项：自称 `petSelfName`、对访客的称呼 `petUserTitle`、空闲台词 `petTips`（多行；`{self}`/`{user}` 占位符；留空用内置四句）、默认停靠 `petDock`（right/left）、允许拖动 `petDraggable`。
- 表情状态：`petStates`（可勾选 star 星星眼 / heart 爱心 / tearful 委屈 / take 生气 / speechless 无语 / smile 微笑，至少一项；访客点击时从勾选项里随机挑一个）。
- 自动轮换：`petStateRotate`（默认开）+ `petStateInterval`（30–600 秒，默认 120），空闲时按间隔自己换表情；页面切到后台或正在拖动时跳过。
- 「活起来」的实现：视线跟随 `AngleX/Y`+`EyeBallX/Y`、呼吸 `ParamBreath`、眨眼 `EyeLOpen/EyeROpen` 都由前端每帧写模型参数，不依赖动作文件；模型若缺少某个参数会自动跳过。
- 装扮菜单：桌宠旁有一个 🎀 小按钮（按钮跟着舞台走，停靠左/右都贴在舞台外侧），点开可切「水泡 / 水面桌」、换桌面摆件（小鸭子 / 水神瞳 / 史莱姆 / 纠缠之源 / 小海马）、戴猫耳。选择只存访客浏览器 `localStorage['luna-pet-outfit']`，不落库、不上报；换模型若缺对应参数会自动忽略。水印参数（`ParamObj_Watermark_Author`）故意不放进菜单。
- 对话气泡：`blog-web/src/components/pet/PetCompanion.vue` 里用全局样式覆盖 `#oml2d-tips`（圆角 15px、渐变底、底部小尾巴、上方 10px 定位），深浅色跟随主题（运行时给气泡打 `data-luna-theme`）；如气泡盖住头部，调「显示大小」或改该样式块里的 `bottom`。

**「活起来」驱动**：模型自带动作只有 1 段且只驱动特效参数，身体/眼睛/呼吸由前端 `PetCompanion.vue` 每帧写参数实现——视线跟随（AngleX/Y、EyeBallX/Y）、自动眨眼（EyeLOpen/EyeROpen）、呼吸（ParamBreath）、点击随机表情（ParamExp_*）+ 一句台词。参数名来自模型 cdi3.json；若换模型缺少某参数，驱动会自动跳过（`getParameterIndex < 0`），不会报错。

### 0.12.1 后台专用域名（myadmin.furinaluna.top）
- 443 上多了一个 `server`（`docker/nginx.conf` 末尾）：只放行 `/admin/`、`/assets/`、`/api/`、`/uploads/`，其余路径一律 404；主域名的 `/admin/` 仍然只允许 127.0.0.1/内网（SSH 隧道继续可用）。
- 证书 SAN 已包含 `myadmin.furinaluna.top`；`deploy/ops/https-cert.sh` 默认签发/续期都会带这三个域名（可用 `LUNA_CERT_DOMAINS` 覆盖）。
- 安全边界：后台登录走限流（`api_login` 6r/m），JWT 鉴权 + 首登强改密；**不要再把主域名的 `/admin/` 放开**，如需更强防护可再加 IP 白名单或二次验证。
- 进入方式：`https://myadmin.furinaluna.top/admin/`（或走隧道 `http://127.0.0.1:8080/admin/`）。

### 0.12.2 备案信息展示（ICP / 公安联网备案）
- ICP 号：后台「基础信息 → ICP 备案号」，页脚展示并链接 `beian.miit.gov.cn`。
- 公安备案号：后台「基础信息 → 公安备案号」，格式如 `赣公网安备3607020200xxxx号`；页脚会自动补警徽图标 + 链接 `https://beian.mps.gov.cn/#/query/webSearch?code=<号码里的数字>`。留空则不显示。
- 提示：ICP 通过后 30 日内到 `beian.mps.gov.cn` 办理公安联网备案，通过后把号码填进后台即可，无需发版。

### 0.14 边缘入口 edge（博客与 FurinaIndex 解耦）

从 2026-12 起，公网 80/443 不再由博客 web 容器直接占用，而是由一个独立的 **edge** 容器统一接管：

| 域名 | 转发到 | 说明 |
| --- | --- | --- |
| `furinaluna.top` / `www` | `luna-blog-web:80` | 博客前台 |
| `myadmin.furinaluna.top` | `luna-blog-web:80` | 后台（只开 /admin/、/api/） |
| `cli.furinaluna.top` | `index-web:80` | FurinaIndex（独立 compose） |

- edge 配置：宿主机 `/var/www/luna-blog/edge/nginx.conf`（仓库 `deploy/edge/nginx.conf`），改完 `docker exec luna-blog-edge-1 nginx -t && docker exec luna-blog-edge-1 nginx -s reload`。
- 网络：`edge-net`（外部网络）。edge、`luna-blog-web`、`index-web` 接进来；两个站点的 api/db 各自私有网络，互不可见。
- 解耦效果：`docker stop luna-blog-web-1` 时 `cli` 仍可访问；停掉 FurinaIndex 的容器也不影响博客。只有 edge 容器本身是共用的单点。
- 证书续期改为纯 webroot（`deploy/ops/https-cert.sh`），不再停/启任何站点容器；续期后 reload edge 即可。
- 博客后台的 SSH 隧道不变：`ssh -L 8080:127.0.0.1:8080 ubuntu@43.143.72.12` → `http://127.0.0.1:8080/admin/`。
- 后台路径的 IP 白名单依赖 `X-Real-IP`：web 容器 nginx 已 `set_real_ip_from 172.16.0.0/12` 并 `real_ip_header X-Real-IP`，edge 会带上真实客户端 IP；新增代理层时记得同步这段配置。

### 0.13 HTTPS 常见故障排查
- **公网 443 连不上、但服务器本机 `curl --resolve` 200**：先看 `sudo ufw status`（应含 443），再看腾讯云轻量控制台 →「防火墙」是否放行 TCP:443（云侧与 ufw 独立，只放行 80 会让 http 能访问、https 超时）。
- **证书签发报 `Bind for 0.0.0.0:80 failed`**：`luna-blog-healthcheck-docker.timer` 每分钟会把停掉的 web 容器拉起，`https-cert.sh` 已内置「先 stop timer、再 stop 容器、EXIT 时恢复」，手工签发时也要照做。
- **QQ 音乐在 https 下不播**：QQ 直链是 http，会被混合内容拦截；前端已自动改走 `/api/music/stream?url=...`（白名单主机 + Range 透传），排查时直接 `curl -I "https://furinaluna.top/api/music/stream?url=<编码后的 http 直链>"` 看是否 200/audio。
- 后台仍只走隧道：`ssh -L 8080:127.0.0.1:8080 ubuntu@43.143.72.12` → `http://127.0.0.1:8080/admin/`（HTTPS 上线后这条不变）。

### 0.12 HTTPS（furinaluna.top）

- 域名：`furinaluna.top` / `www.furinaluna.top`（A 记录指向 `43.143.72.12`，DNSPod）。
- 证书：Let's Encrypt，落在宿主机 `/var/www/luna-blog/secrets/letsencrypt`，compose 只读挂进 web 容器 `/etc/letsencrypt`。
- 端口分工（`docker/nginx.conf`）：80 = ACME 挑战 + 301 跳 HTTPS；443 = 正式站点（规则在 `docker/nginx-site.conf`，80 与 443 共用）。
- 签发/续期：`sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh`（首次 standalone，会短暂停 web 容器并暂停健康检查 timer；有证书后走 webroot 续期，不中断）。
- 自动续期：`luna-blog-certbot.timer`（每日 04:10 + 30m 随机延迟）。
- 换绑/新增域名：改 `docker/nginx.conf` 的 `server_name` 与证书路径 → 重新签发 → `git push` 重新构建 web 镜像。
- 环境变量：`api.env` 的 `SITE_URL=https://furinaluna.top`、`CORS_ORIGINS=https://furinaluna.top,https://www.furinaluna.top,http://43.143.72.12`；改完 `docker compose up -d api`。
- 自查：`curl -I http://furinaluna.top` 应 301；`curl -I https://furinaluna.top` 应 200 且带 `strict-transport-security`；`curl -s https://furinaluna.top/api/health` 应 `"code":0`。

## 1. 架构与路径总览

### 1.1 请求链路

```
浏览器 ──HTTP:80──> nginx
                     ├─ /                 → /var/www/luna-blog/current/web       （blog-web 静态）
                     ├─ /assets/          → current/web/assets                   （长缓存）
                     ├─ /admin/           → current/admin（仅 127.0.0.1/::1）    （blog-admin，base=/admin/）
                     ├─ /api/             → 反代 http://127.0.0.1:3000           （blog-server）
                     ├─ /uploads/         → /var/www/luna-blog/data/uploads      （用户上传）
                     └─ /robots.txt /sitemap.xml /rss.xml → 反代 127.0.0.1:3000
                                          blog-server（systemd: luna-blog.service，User=luna-blog，PORT=3000）
```

备案期后台访问方式（公网不允许直连 `/admin/`）：

```bash
# 本机执行，把服务器 127.0.0.1:80 映射到本机 8080
ssh -L 8080:127.0.0.1:80 ubuntu@43.143.72.12
# 浏览器打开 http://127.0.0.1:8080/admin/
```

### 1.2 目录与权限（服务器）

| 路径 | 属主:属组 | 权限 | 用途 |
| --- | --- | --- | --- |
| `/var/www/luna-blog` | `root:root` | `755` | 站点根，**deploy 不可写**（软链必须 sudo 创建） |
| `/var/www/luna-blog/src` | `deploy:deploy` | `755` | 后端源码根 |
| `/var/www/luna-blog/src/blog-server` | `deploy:deploy` | `755` | Node 应用（`.env` 除外，见下） |
| `/var/www/luna-blog/releases/<版本>` | `deploy:deploy` | `755` | 前端产物 `web/` + `admin/` |
| `/var/www/luna-blog/current` | `root` 创建的软链 | — | → `releases/<版本>` |
| `/var/www/luna-blog/data` | `luna-blog:luna-blog` | `750` | 运行期数据 |
| `/var/www/luna-blog/data/uploads` | `luna-blog:luna-blog` | `750` | 上传文件（后端唯一可写目录） |
| `/var/www/luna-blog/secrets` | `root:luna-blog` | `750` | 密钥目录 |
| `secrets/mysql.txt` | `root:luna-blog` | `640` | `DB_NAME` / `DB_USER` / `DB_PASSWORD` |
| `secrets/admin.txt` | `root:luna-blog` | `640` | `ADMIN_USERNAME` / `ADMIN_PASSWORD` |
| `secrets/jwt.txt` | `root:luna-blog` | `640` | `JWT_SECRET` |
| `/var/www/luna-blog/backups` | `root:root` | `700` | 备份产物 |
| `/var/www/luna-blog/src/deploy/ops` | `deploy:deploy` | `755` | 本手册配套脚本落点 |
| `/etc/systemd/system/luna-blog.service` | `root:root` | `644` | 后端服务单元 |
| `/etc/nginx/sites-available/luna-blog` | `root:root` | `644` | 站点配置 |

### 1.3 账号

| 账号 | 用途 | 说明 |
| --- | --- | --- |
| `ubuntu` | 登录/运维 | 云厂商默认账号，带 sudo |
| `deploy` | 部署、切软链、pnpm install | 有 `sudo NOPASSWD`（`/etc/sudoers.d/90-deploy`，**待验证** 文件名） |
| `luna-blog` | 运行后端的系统用户 | `nologin`，只能读源码、写 `data/uploads`、读 `.env` |

### 1.4 关键常量（与 `deploy/ops/lib.sh` 一致）

| 变量 | 值 |
| --- | --- |
| `APP_ROOT` | `/var/www/luna-blog` |
| `SRC_DIR` | `/var/www/luna-blog/src` |
| `RELEASES_DIR` | `/var/www/luna-blog/releases` |
| `CURRENT_LINK` | `/var/www/luna-blog/current` |
| `UPLOAD_DIR` | `/var/www/luna-blog/data/uploads` |
| `SECRETS_DIR` | `/var/www/luna-blog/secrets` |
| `BACKUP_DIR` | `/var/www/luna-blog/backups` |
| `SERVICE` | `luna-blog` |
| `HEALTH_URL` | `http://127.0.0.1:3000/api/health` |
| `KEEP_RELEASES` / `KEEP_DAYS` / `KEEP_WEEKS` | `5` / `7` / `4` |

---

## 2. 首次部署

以下命令默认在服务器上以带 sudo 的账号执行；`<...>` 为需要替换的值。

### 2.1 系统准备与账号

```bash
sudo apt-get update && sudo apt-get upgrade -y
sudo apt-get install -y curl ca-certificates rsync nginx mysql-server \
  mysql-client gzip tar coreutils util-linux ufw fail2ban

# 部署账号（如云镜像已自带则跳过）
sudo adduser --disabled-password --gecos "" deploy
sudo usermod -aG sudo deploy
echo 'deploy ALL=(ALL) NOPASSWD:ALL' | sudo tee /etc/sudoers.d/90-deploy
sudo chmod 440 /etc/sudoers.d/90-deploy
sudo visudo -c

# 后端运行账号（系统用户，不建 home、不可登录）
sudo adduser --system --group --no-create-home --shell /usr/sbin/nologin luna-blog
```

把本机公钥追加到 `/home/deploy/.ssh/authorized_keys`（`ubuntu` 同理），随后确认 `ssh deploy@43.143.72.12` 可免密登录。

### 2.2 目录与权限

```bash
sudo mkdir -p /var/www/luna-blog/{src,releases,data/uploads,secrets,backups}
sudo chown root:root /var/www/luna-blog
sudo chmod 755 /var/www/luna-blog

sudo chown -R deploy:deploy /var/www/luna-blog/src /var/www/luna-blog/releases

sudo chown -R luna-blog:luna-blog /var/www/luna-blog/data
sudo chmod 750 /var/www/luna-blog/data /var/www/luna-blog/data/uploads

sudo chown root:luna-blog /var/www/luna-blog/secrets
sudo chmod 750 /var/www/luna-blog/secrets

sudo chown root:root /var/www/luna-blog/backups
sudo chmod 700 /var/www/luna-blog/backups
```

> `/var/www/luna-blog` 属 `root:root 755`，因此 `current` 软链由 root（`sudo ln -sfn`）创建，deploy 不能直接改。

### 2.3 MySQL

```bash
sudo mysql <<'SQL'
CREATE DATABASE IF NOT EXISTS luna_blog
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'luna_blog'@'127.0.0.1' IDENTIFIED BY '<强随机密码>';
GRANT ALL PRIVILEGES ON luna_blog.* TO 'luna_blog'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL

# 验证
mysql -h 127.0.0.1 -u luna_blog -p -e 'SELECT DATABASE(), VERSION();'
```

> MySQL 8 默认 `caching_sha2_password`，`mysql2` 驱动支持；若连接报认证错误，见 §7「MySQL 认证」。
> **待验证**：本机 MySQL root 的认证方式（`auth_socket` 还是密码），决定要不要 `sudo mysql`。

### 2.4 Node.js 24 与 pnpm

```bash
curl -fsSL https://deb.nodesource.com/setup_24.x | sudo -E bash -
sudo apt-get install -y nodejs
sudo npm i -g pnpm

/usr/bin/node -v      # 期望 v24.x
pnpm -v
sudo -u deploy bash -lc 'command -v pnpm'   # backend-release.sh 用 deploy 身份跑 pnpm
```

> 单元里 `ExecStart=/usr/bin/node` 写死系统路径，不要依赖 nvm。

### 2.5 上传后端源码

在本机仓库根目录执行（Git Bash）：

```bash
# 后端源码
rsync -az --delete -e ssh \
  --exclude node_modules --exclude .env \
  blog-server/ deploy@43.143.72.12:/var/www/luna-blog/src/blog-server/

# 运维脚本与配置（release.sh / backup.sh 等要在服务器上可用）
rsync -az -e ssh deploy/ ubuntu@43.143.72.12:/var/www/luna-blog/src/deploy/
rsync -az -e ssh docs/ops/ ubuntu@43.143.72.12:/var/www/luna-blog/src/docs/ops/

# 服务器上修正属主并加执行权限
sudo chown -R deploy:deploy /var/www/luna-blog/src
sudo chmod +x /var/www/luna-blog/src/deploy/ops/*.sh
```

### 2.6 三个密钥文件与 `.env`

```bash
# 生成强密码示例
openssl rand -base64 24

# 1) 数据库密钥：每行 KEY=VALUE，不要 export、不要引号
sudo tee /var/www/luna-blog/secrets/mysql.txt >/dev/null <<'EOF'
DB_NAME=luna_blog
DB_USER=luna_blog
DB_PASSWORD=<强随机密码>
EOF

# 2) 后台初始管理员（init-db 用）
sudo tee /var/www/luna-blog/secrets/admin.txt >/dev/null <<'EOF'
ADMIN_USERNAME=admin
ADMIN_PASSWORD=<至少 8 位的强密码>
EOF

# 3) JWT 密钥（至少 16 位，建议 32+）
sudo tee /var/www/luna-blog/secrets/jwt.txt >/dev/null <<'EOF'
JWT_SECRET=<openssl rand -base64 32 的输出>
EOF

sudo chown root:luna-blog /var/www/luna-blog/secrets/*.txt
sudo chmod 640 /var/www/luna-blog/secrets/*.txt
```

`/var/www/luna-blog/src/blog-server/.env`（应用启动时由 dotenv 读取，**必须**属 `root:luna-blog 640`，deploy 读不到属正常）：

```bash
sudo tee /var/www/luna-blog/src/blog-server/.env >/dev/null <<'EOF'
NODE_ENV=production
PORT=3000
DB_HOST=127.0.0.1
DB_PORT=3306
DB_NAME=luna_blog
DB_USER=luna_blog
DB_PASSWORD=<与 secrets/mysql.txt 一致>
JWT_SECRET=<与 secrets/jwt.txt 一致>
JWT_EXPIRES_IN=7d
UPLOAD_DIR=/var/www/luna-blog/data/uploads
UPLOAD_MAX_IMAGE_MB=5
UPLOAD_MAX_FILE_MB=10
SITE_URL=http://43.143.72.12
CORS_ORIGINS=http://43.143.72.12

# init-db 创建首个管理员用（首次初始化后可删掉这两行）
ADMIN_USERNAME=admin
ADMIN_PASSWORD=<与 secrets/admin.txt 一致>
EOF
sudo chown root:luna-blog /var/www/luna-blog/src/blog-server/.env
sudo chmod 640 /var/www/luna-blog/src/blog-server/.env

# 让 luna-blog 能进入源码目录
sudo -u luna-blog test -r /var/www/luna-blog/src/blog-server/.env && echo '.env 可读：OK'
```

> **待验证**：环境变量全集以 `src/config/index.js` 的 zod schema 为准（本文件按该 schema 整理）。
> 注意：`.env` 与 `secrets/*.txt` 有重复字段（DB_*、JWT_SECRET、ADMIN_*），改动时**两处一起改**，否则备份/init-db 会用到旧密码。

### 2.7 安装依赖、初始化数据库、语法自检

```bash
cd /var/www/luna-blog/src/blog-server

sudo -u deploy bash -lc 'cd /var/www/luna-blog/src/blog-server && pnpm install --prod --frozen-lockfile'

# 建表 + 建管理员 + 种子配置（需要能读 .env，因此用 luna-blog 身份）
sudo -u luna-blog env HOME=/tmp /usr/bin/node scripts/init-db.js

# 语法/依赖自检（scripts/check.js 会 import src/app.js，同样需要 luna-blog 身份）
sudo -u luna-blog env HOME=/tmp /usr/bin/node scripts/check.js
```

期望：init-db 输出「初始化完成」，表数 16（`category, tag, article, article_tag, comment, like_record, album, photo, site_config, resource, talk, message, friend_link, notification, user, visit`）。

### 2.8 systemd 单元

```bash
sudo cp /var/www/luna-blog/src/deploy/systemd/luna-blog.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now luna-blog
sudo systemctl status luna-blog --no-pager

# 验证：本机 curl 必须通
curl -fsS http://127.0.0.1:3000/api/health
```

> **待验证**：线上单元以 `systemctl cat luna-blog` 为准；`deploy/systemd/luna-blog.service` 是据部署事实整理的副本，若两者有差异，请把线上内容回写到仓库。

### 2.9 Nginx

```bash
sudo apt-get install -y nginx

sudo cp /var/www/luna-blog/src/deploy/nginx/luna-blog-headers.conf /etc/nginx/snippets/
sudo cp /var/www/luna-blog/src/deploy/nginx/luna-blog-proxy.conf   /etc/nginx/snippets/
sudo cp /var/www/luna-blog/src/deploy/nginx/luna-blog.conf         /etc/nginx/sites-available/luna-blog

sudo ln -sfn /etc/nginx/sites-available/luna-blog /etc/nginx/sites-enabled/luna-blog
sudo rm -f /etc/nginx/sites-enabled/default

sudo nginx -t && sudo systemctl reload nginx
```

> **待验证**：限流 zone（`api_general` / `api_write` / `api_login`）与 `upstream luna_blog_api` 写在站点文件顶部，依赖 `sites-enabled/*` 被 include 在 `http {}` 内。如果 `/etc/nginx/conf.d/` 里已有同名 zone，`nginx -t` 会报 `duplicate zone`，此时删掉重复定义（保留一份即可）。

### 2.10 构建并发布前端

本机（Windows Git Bash，仓库根目录）：

```bash
bash deploy/ops/build-local.sh
# 产物：build/release-<版本>.tgz（版本默认 date +%Y%m%d-%H%M）
scp build/release-<版本>.tgz ubuntu@43.143.72.12:/tmp/release-<版本>.tgz
```

服务器：

```bash
sudo bash /var/www/luna-blog/src/deploy/ops/release.sh <版本>
```

### 2.11 定时任务（健康检查 + 备份）

```bash
sudo cp /var/www/luna-blog/src/deploy/systemd/luna-blog-healthcheck.* /etc/systemd/system/
sudo cp /var/www/luna-blog/src/deploy/systemd/luna-blog-backup.*      /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now luna-blog-healthcheck.timer luna-blog-backup.timer

systemctl list-timers 'luna-blog-*' --no-pager
sudo systemctl start luna-blog-backup.service   # 手动跑一次验证
sudo systemctl status luna-blog-backup.service --no-pager
```

---

## 3. 日常发布流程

### 3.0 一键部署（Windows 本机，最省事）

把「构建 → 上传 → 切版本 → 健康检查」包成一条命令：

```powershell
# 在仓库根目录（Git Bash / PowerShell 均可，用 Windows PowerShell 5.1 也行）
.\deploy\ops\deploy.ps1                 # 等价于 -Target web：发前台 + 后台
.\deploy\ops\deploy.ps1 -Target server  # 只更新后端（blog-server 源码包 → backend-release.sh）
.\deploy\ops\deploy.ps1 -DryRun         # 只打印要执行的命令，不落地
.\deploy\ops\deploy.ps1 -Version 20261127-1200 -Target web
```

- 它做的就是 3.1 / 3.2 的手工步骤，额外带：健康检查失败即报错、末尾打印回滚命令。
- 前置条件：本机能跑 `git`/`node`/`pnpm`，且能免密 `ssh ubuntu@43.143.72.12`（本机实际工具链：`node` 在 `D:\Dev\Node\node24`、Git 在 `D:\Dev\Git`）。
- 脚本会自动把 node 目录注入 PATH，并设置 `MSYS_NO_PATHCONV=1`（否则 Git Bash 会把 `--base=/admin/` 改写成 Windows 路径，后台产物引用全坏）。
- 如果改了脚本本身：`edit` 工具会写成无 BOM 的 UTF-8，Windows PowerShell 5.1 会按 ANSI 读而报语法错，需要重新加 BOM：

```powershell
$p='.\deploy\ops\deploy.ps1'
$t=[IO.File]::ReadAllText($p,(New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText($p,$t,(New-Object Text.UTF8Encoding($true)))
```

### 3.1 前端（改了 blog-web / blog-admin）

```
改代码 → 本机 bash deploy/ops/build-local.sh → scp 到 /tmp/
       → 服务器 release.sh <版本>（解包→chown→nginx -t→切 current→reload→健康检查→保留 5 版）
       → 验证首页 / 后台 / API
```

```bash
# 本机
VERSION=$(date +%Y%m%d-%H%M) bash deploy/ops/build-local.sh
scp build/release-$VERSION.tgz ubuntu@43.143.72.12:/tmp/release-$VERSION.tgz

# 服务器
sudo bash /var/www/luna-blog/src/deploy/ops/release.sh $VERSION

# 验证
curl -I http://43.143.72.12/
curl -s  http://43.143.72.12/api/health
curl -I http://43.143.72.12/rss.xml
```

后台验证要开隧道：`ssh -L 8080:127.0.0.1:80 ubuntu@43.143.72.12` → `http://127.0.0.1:8080/admin/`。
注意浏览器的旧 `index.html` 缓存：Ctrl+F5 强刷，或确认响应头 `Cache-Control: no-cache`。

### 3.2 后端（改了 blog-server）

```bash
# 本机：把源码推到服务器临时目录
rsync -az --delete -e ssh --exclude node_modules --exclude .env \
  blog-server/ ubuntu@43.143.72.12:/tmp/blog-server/

# 服务器：同步 → pnpm install → 语法自检 → 重启 → 健康检查
sudo bash /var/www/luna-blog/src/deploy/ops/backend-release.sh /tmp/blog-server

# 只改了 .env / secrets，不动代码时：
sudo systemctl restart luna-blog
```

`backend-release.sh` 的关键点：

- rsync 带 `--delete`，但**排除** `node_modules` 与 `.env`（线上 `.env` 不会被覆盖）；
- `pnpm install --prod --frozen-lockfile` 以 `deploy` 身份执行（避免 `node_modules` 变 root 属主）；
- 自检命令固定为 `sudo -u luna-blog env HOME=/tmp /usr/bin/node scripts/check.js`（deploy 读不了 `.env`）；
- 失败会自动打印 `systemctl status luna-blog` 与 `journalctl -u luna-blog -n 80`。

### 3.3 发布前/后检查清单

发布前：`systemctl is-active luna-blog`、`df -h /var/www/luna-blog`、本机 `pnpm -C blog-web build` 通过。
发布后：`/api/health` 返回 `{"code":0,...}`、首页 200、`/rss.xml` 200、后台隧道可登录、上一版本仍在 `releases/`。

### 3.4 GitHub Actions 自动发布（push 即上线）

仓库里有两个工作流，push 到 `main` 命中路径时自动构建并发布：

| 工作流 | 触发路径 | 做什么 |
| --- | --- | --- |
| `.github/workflows/deploy-web.yml` | `blog-web/**`、`blog-admin/**`、`deploy/ops/{build-local,release,lib}.sh` | ubuntu runner 上 `build-local.sh` 构建 → scp 发布包 → 服务器 `release.sh` 切版本 → 健康检查 |
| `.github/workflows/deploy-server.yml` | `blog-server/**`、`deploy/ops/{backend-release,lib}.sh` | runner 上 `pnpm install + pnpm build` 自检 → 打源码包 → scp → 服务器 `backend-release.sh` 同步重启 → 健康检查 |

两个都要在 **repo → Settings → Secrets and variables → Actions** 配好（只需一次）：

| Secret | 必填 | 值 |
| --- | --- | --- |
| `LUNA_SSH_HOST` | 是 | `43.143.72.12` |
| `LUNA_SSH_KEY` | 是 | CI 专用私钥全文（含 `-----BEGIN/END OPENSSH PRIVATE KEY-----`，末尾保留换行） |
| `LUNA_SSH_USER` | 否 | 默认 `ubuntu` |
| `LUNA_SSH_PORT` | 否 | 默认 `22` |

CI 私钥的公钥已在服务器 `ubuntu:~/.ssh/authorized_keys`（注释 `github-actions@luna-blog`）。轮换方法：

```bash
ssh-keygen -t ed25519 -C "github-actions@luna-blog" -f ~/.ssh/luna-ci-deploy -N ''
# 公钥追加到 ubuntu@43.143.72.12:~/.ssh/authorized_keys，私钥贴进 LUNA_SSH_KEY
```

要点：
- runner 只需**出站**访问服务器 22 端口，服务器不需要能访问 GitHub（它现在连不上）；
- 想让服务器也能 `git pull` 才需要额外配代理/SSH-over-443，不配也不影响 Actions；
- 发布失败不影响线上：`release.sh` 是「解包 → `nginx -t` → 切软链」的原子流程，失败停在旧版本；
- 手动补发：Actions 页面选 `deploy-web` / `deploy-server` → **Run workflow**；
- 工作流也用 `concurrency` 串行化，避免两次 push 抢同一个 `current` 软链。

---

## 4. 回滚

```bash
# 1) 列出可用版本（最新在前，标出当前版本）
bash /var/www/luna-blog/src/deploy/ops/rollback.sh

# 2) 切回某个版本（会 nginx -t → ln -sfn → reload → 健康检查，并写 ROLLBACK.log）
sudo bash /var/www/luna-blog/src/deploy/ops/rollback.sh 20261125-2130

# 3) 验证
curl -I http://43.143.72.12/
curl -s http://43.143.72.12/api/health
tail -n 10 /var/www/luna-blog/releases/ROLLBACK.log
```

- 回滚只切**前端静态产物**。后端代码回滚：用 `backend-release.sh` 指向上一份源码目录重新部署并重启。
- 若要回滚到已被清理的旧版本（超过 5 个），从备份/本机 `build/` 里找 tgz，重新 `release.sh`。
- 回滚记录格式：`ROLLBACK at 2026-11-26T22:50:00+08:00 to 20261125-2130`。

---

## 5. 备份与恢复演练

### 5.1 备份

```bash
# 手动触发（定时器每天 03:30 自动跑）
sudo bash /var/www/luna-blog/src/deploy/ops/backup.sh

# 查看产物
sudo ls -lh /var/www/luna-blog/backups/
sudo cd /var/www/luna-blog/backups && sudo sha256sum -c SHA256SUMS

# 定时器状态
systemctl list-timers 'luna-blog-*' --no-pager
sudo journalctl -u luna-blog-backup.service -n 50 --no-pager
```

产物命名：`db-<YYYYmmdd-HHMMSS>.sql.gz`、`uploads-<YYYYmmdd-HHMMSS>.tar.gz`、`SHA256SUMS`；周日额外生成 `*-weekly` 硬链接。
保留：每日 7 天、每周 4 份（脚本内实现）。`flock` 防止并发，先写 `.partial` 再原子 `mv`。

### 5.2 恢复演练（每季度至少一次，**不要**直接在生产库上试）

```bash
# 1) 恢复到演练库（默认 luna_blog_restore_test，绝不会默认覆盖生产库）
sudo bash /var/www/luna-blog/src/deploy/ops/restore.sh \
  /var/www/luna-blog/backups/db-20261126-033000.sql.gz

# 脚本会校验：表数应 16、user 表行数；不符合会以非 0 退出

# 2) 附带校验上传包（只解压到临时目录，不写 data/uploads）
sudo bash /var/www/luna-blog/src/deploy/ops/restore.sh \
  /var/www/luna-blog/backups/db-20261126-033000.sql.gz \
  --uploads /var/www/luna-blog/backups/uploads-20261126-033000.tar.gz

# 3) 人工比对（结构 / 行数 / 抽样）
#    restore.sh 用的是 MySQL root 的 unix socket 认证（sudo mysql），
#    因为应用账号 luna 只有 luna_blog.* 权限，建/写演练库会 1044。
sudo mysqldump --no-data luna_blog             > /tmp/prod-schema.sql
sudo mysqldump --no-data luna_blog_restore_test > /tmp/restore-schema.sql
diff /tmp/prod-schema.sql /tmp/restore-schema.sql

sudo mysql -e "SELECT table_name, table_rows FROM information_schema.tables
  WHERE table_schema IN ('luna_blog','luna_blog_restore_test') ORDER BY table_name;"
sudo mysql -e "SELECT COUNT(*) FROM luna_blog_restore_test.user;"

# 4) 演练结束后清理
sudo mysql -e 'DROP DATABASE luna_blog_restore_test;'
```

### 5.3 真发生数据损坏时的恢复（生产库，危险）

```bash
# 0) 先停写，避免恢复期间产生新数据
sudo systemctl stop luna-blog

# 1) 先备份"当前坏状态"，留证据
sudo bash /var/www/luna-blog/src/deploy/ops/backup.sh

# 2) 覆盖生产库（必须显式 --force-prod，并交互输入库名确认）
sudo bash /var/www/luna-blog/src/deploy/ops/restore.sh \
  /var/www/luna-blog/backups/db-<要恢复的时间点>.sql.gz luna_blog --force-prod

# 3) 恢复上传目录（先对比，再决定是否 --delete）
sudo rsync -av --ignore-existing /tmp/恢复的上传目录/uploads/ /var/www/luna-blog/data/uploads/

# 4) 启动并验证
sudo chown -R luna-blog:luna-blog /var/www/luna-blog/data/uploads
sudo systemctl start luna-blog
curl -s http://127.0.0.1:3000/api/health
```

---

## 6. 健康检查与日志

### 6.1 健康检查

- 探针：`GET http://127.0.0.1:3000/api/health`，返回 `{"code":0,"message":"ok","data":{"status":"up",...}}`。
- 定时：`luna-blog-healthcheck.timer`（`OnBootSec=60s`、`OnUnitActiveSec=60s`）→ `healthcheck.sh`：
  连续 3 次失败才 `systemctl restart luna-blog`；重启后仍失败则 `logger -t luna-healthcheck` + 非 0 退出（`systemctl --failed` 可见）；磁盘 >80% 也会 `logger` 告警。

```bash
systemctl list-timers 'luna-blog-*' --no-pager
sudo journalctl -t luna-healthcheck -n 50 --no-pager
sudo systemctl status luna-blog-healthcheck.service --no-pager
```

### 6.2 应用日志（journald）

```bash
sudo journalctl -u luna-blog -f
sudo journalctl -u luna-blog --since "30 min ago" --no-pager
sudo journalctl -u luna-blog -p err -n 100 --no-pager
sudo journalctl -u luna-blog -o json-pretty -n 20 --no-pager
sudo journalctl --disk-usage
sudo journalctl --vacuum-size=200M          # 磁盘紧张时清理
```

### 6.3 Nginx 日志

```bash
tail -f /var/log/nginx/luna-blog.access.log
tail -f /var/log/nginx/luna-blog.error.log
sudo nginx -T | grep -E 'limit_req_zone|client_max_body_size|server_name'
sudo logrotate -d /etc/logrotate.d/nginx    # 干跑验证轮转配置
```

> Nginx 默认由 `/etc/logrotate.d/nginx` 每日轮转并保留 14 份；如需调整保留天数，编辑该文件后 `sudo logrotate -f /etc/logrotate.d/nginx`。

### 6.4 MySQL 慢查询

```bash
# 临时开启（重启失效）
sudo mysql -e "SET GLOBAL slow_query_log=1; SET GLOBAL long_query_time=1;"
sudo mysql -e "SHOW VARIABLES LIKE 'slow_query_log%'; SHOW VARIABLES LIKE 'long_query_time';"
sudo tail -f /var/log/mysql/mysql-slow.log
```

持久化（**待验证** 目录名可能因 MySQL 版本而异）：

```bash
sudo tee /etc/mysql/mysql.conf.d/zz-slow.cnf >/dev/null <<'EOF'
[mysqld]
slow_query_log = 1
slow_query_log_file = /var/log/mysql/mysql-slow.log
long_query_time = 1
EOF
sudo systemctl restart mysql
```

### 6.5 常用巡检一行命令

```bash
systemctl is-active luna-blog nginx mysql; \
curl -fsS http://127.0.0.1:3000/api/health; \
df -h /var/www/luna-blog; free -m; \
ls -lh /var/www/luna-blog/backups | tail -n 5
```

---

## 7. 常见故障排查

| 现象 | 优先排查 | 处理 |
| --- | --- | --- |
| **502 Bad Gateway** | 后端是否在跑：`systemctl status luna-blog`；`curl -i http://127.0.0.1:3000/api/health`；`journalctl -u luna-blog -n 100` | 起服务；`.env` 缺失/权限错；MySQL 未启动；端口不是 3000 |
| **403 /admin/** | 这是**预期**：只允许 `127.0.0.1/::1`，公网访问必须 403 | 用 SSH 隧道访问；不要为了让公网能开来删 `deny all`（备案期） |
| **403 /uploads/xxx** | 文件属主/权限：`namei -l /var/www/luna-blog/data/uploads/xxx` | 目录 `luna-blog:luna-blog 750`；新文件由后端写入，若手工拷入需 `chown luna-blog:luna-blog` |
| **404 首页正常但刷新子路由 404** | `current` 软链与 `try_files` | `ls -l /var/www/luna-blog/current`；确认 `try_files $uri $uri/ /index.html` |
| **404 /admin/assets/xxx** | 构建时没带 base | 用 `pnpm -C blog-admin build --base=/admin/`（build-local.sh 会校验 `/admin/assets/` 引用） |
| **404 全部静态资源** | `current` 指向的版本目录不完整 | `ls /var/www/luna-blog/releases/`；`release.sh` 重新发布；或 `rollback.sh` |
| **500 API 报错** | `journalctl -u luna-blog -n 100`；`.env` 能否被 luna-blog 读到；DB 连通性 | `sudo -u luna-blog env HOME=/tmp /usr/bin/node scripts/check.js`；修 `.env` 权限 `root:luna-blog 640` |
| **413 Request Entity Too Large** | `client_max_body_size` 与后端 `UPLOAD_MAX_*` | 当前 12m（图片 5MB/文件 10MB）；`sudo nginx -T \| grep client_max_body_size` |
| **上传 EACCES / EROFS** | `ReadWritePaths`、`ProtectSystem=strict`、目录属主 | `sudo -u luna-blog test -w /var/www/luna-blog/data/uploads && echo OK`；`chown -R luna-blog:luna-blog data/uploads`；确认单元里 `Environment=UPLOAD_DIR=...` |
| **429 Too Many Requests** | 命中限流：`api_general 20r/s burst 40`、`api_write 2r/s`、`api_login 6r/m` | 看 access log；正常流量可调 zone（改站点文件→`nginx -t`→reload）；前台批量点赞会触发 `api_write` |
| **磁盘满** | `df -h`、`du -sh /var/www/luna-blog/*`、`journalctl --disk-usage` | 清理旧备份/日志；`journalctl --vacuum-size=200M`；备份保留策略见 §5 |
| **端口 3000 被占用** | `sudo ss -ltnp \| grep :3000` | 杀掉残留进程或改 `PORT`（同时改 `.env` 与 `HEALTH_URL`/nginx upstream） |
| **systemd 起不来且提示 start-limit** | `systemctl status luna-blog` 里的 `start request repeated too quickly` | 修好根因后 `sudo systemctl reset-failed luna-blog && sudo systemctl start luna-blog` |
| **`duplicate zone` / nginx -t 失败** | zone 在 conf.d 与站点文件重复定义 | 只保留一处；`sudo nginx -T \| grep limit_req_zone` |
| **MySQL 认证失败** | `mysql -h 127.0.0.1 -u luna_blog -p` | 确认 `luna_blog@127.0.0.1` 存在；必要时 `ALTER USER ... IDENTIFIED WITH caching_sha2_password BY '...';` |
| **后台能登录但接口 403** | `/api/admin/` 的 `allow` 列表 | 走隧道时来源是 `127.0.0.1`；若经多层代理需确认 `$remote_addr` |

---

## 8. 备案后切 HTTPS 步骤清单

> 前提：域名备案通过，且 DNS 已解析到 `43.143.72.12`。以下顺序照抄即可，**HSTS 放最后**。

- [ ] **1. DNS**：添加 A 记录 `luna.example.com → 43.143.72.12`；`dig +short luna.example.com` 能看到 IP（生效可能要几分钟到几小时）。
- [ ] **2. server_name**：编辑 `/etc/nginx/sites-available/luna-blog`，改成
      `server_name luna.example.com 43.143.72.12;`（保留 IP 便于过渡期访问），`sudo nginx -t && sudo systemctl reload nginx`。
- [ ] **3. 证书**：`sudo apt-get install -y certbot python3-certbot-nginx`，然后
      `sudo certbot --nginx -d luna.example.com --redirect -m <你的邮箱> --agree-tos --no-eff-email`。
      certbot 会改写站点文件生成 443 server 块与 80→443 跳转；确认改写后**安全头/限流/上传配置仍在**（必要时手工补 `include snippets/luna-blog-headers.conf;`）。
- [ ] **4. 验证 HTTPS**：`curl -I https://luna.example.com/`、`curl -I http://luna.example.com/`（应 301 到 https）、`curl -s https://luna.example.com/api/health`。
- [ ] **5. HSTS（确认全站 HTTPS 正常后再加）**：在 443 server 块加
      `add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;`，`nginx -t` + reload。
- [ ] **6. SITE_URL / CORS**：`.env` 里 `SITE_URL=https://luna.example.com`、`CORS_ORIGINS=https://luna.example.com`，`sudo systemctl restart luna-blog`（影响 RSS/sitemap 里的绝对链接）。
- [ ] **7. 后台隧道**：备案后 `/admin/` 仍只允许本机；隧道改为
      `ssh -L 8080:127.0.0.1:443 ubuntu@43.143.72.12` → `https://127.0.0.1:8080/admin/`（自签/证书域名不匹配时浏览器需接受，或改用 `http://127.0.0.1:80` 隧道）。
- [ ] **8. 自动续期**：`systemctl list-timers | grep certbot`（或 `certbot renew --dry-run` 验证）；续期后 `nginx` 会自动 reload（certbot 部署钩子）。
- [ ] **9. 收尾**：更新 `docs/ops/RUNBOOK.md` 里的域名与 `SITE_URL`；把 `server_name` 的 IP 保留一段时间后再移除。

---

## 9. 安全基线清单

- [ ] **防火墙**：`sudo ufw default deny incoming`、`sudo ufw allow 22,80,443/tcp`、`sudo ufw enable`、`sudo ufw status verbose`。
      注意：云厂商安全组也要只放行 22/80/443（后台不暴露端口，不做额外放行）。
- [ ] **SSH**：`PasswordAuthentication no`、`PermitRootLogin prohibit-password`、`PubkeyAuthentication yes`（`/etc/ssh/sshd_config.d/*.conf`），改完 `sudo sshd -t && sudo systemctl reload ssh`，**另开一个会话验证**再退出。
- [ ] **fail2ban**：`sudo apt-get install -y fail2ban`，启用 `sshd` jail；`sudo fail2ban-client status sshd`。
- [ ] **`/admin/` 与 `/api/admin/` 仅本机**：`sudo nginx -T | grep -A3 'location ^~ /admin/'`；公网必须 403。
- [ ] **`.env`**：`root:luna-blog 640`；`ls -l /var/www/luna-blog/src/blog-server/.env`；绝不放进前端产物/仓库。
- [ ] **`secrets/`**：目录 `root:luna-blog 750`，文件 `640`；`sudo ls -l /var/www/luna-blog/secrets`。
- [ ] **备份目录**：`root:root 700`；备份文件不含明文密码（mysqldump 无 `--password` 参数、用 `MYSQL_PWD` 环境变量）。
- [ ] **密钥保管**：`JWT_SECRET` / DB 密码 / ADMIN 密码只在密码管理器与服务器 `secrets/` 各一份；轮换流程：改 `secrets/*.txt` + `.env` → `systemctl restart luna-blog` → 重新备份 → 旧备份按保留策略过期。
- [ ] **系统更新**：`sudo apt-get update && sudo apt-get upgrade -y`；建议启用 `unattended-upgrades`（至少安全更新）。
- [ ] **日志**：确认 journald 未无限增长（`journalctl --disk-usage`），nginx 日志有轮转。
- [ ] **管理端账号**：首次登录后立即改掉 `needPasswordChange=true` 的初始密码；`user` 表里不应有测试账号。
- [ ] **限流**：`/api/auth/login` 6r/m 生效（`ab`/`curl` 连打应出现 429），访客写接口有 `api_write` 限频。

---

## 10. 运维脚本速查

所有脚本支持 `DRY_RUN=1` 只打印不执行；除 `lib.sh` 外都应为可执行（`chmod +x`）。

| 脚本 | 在哪跑 | 用途 | 示例 |
| --- | --- | --- | --- |
| `deploy/ops/build-local.sh` | 本机 Windows Git Bash | 构建 web+admin 并打 tgz | `VERSION=20261126-2300 bash deploy/ops/build-local.sh` |
| `deploy/ops/release.sh` | 服务器 | 解包、切 `current`、reload、健康检查、清理旧版 | `sudo bash .../release.sh 20261126-2300` |
| `deploy/ops/backend-release.sh` | 服务器 | 同步后端源码、install、自检、重启 | `sudo bash .../backend-release.sh /tmp/blog-server` |
| `deploy/ops/rollback.sh` | 服务器 | 切回旧版本前端 | `sudo bash .../rollback.sh 20261125-2130` |
| `deploy/ops/backup.sh` | 服务器 | MySQL + uploads 备份、sha256、清理 | `sudo bash .../backup.sh` |
| `deploy/ops/restore.sh` | 服务器 | 恢复到演练库/指定库、校验表数 | `sudo bash .../restore.sh <db.sql.gz>` |
| `deploy/ops/healthcheck.sh` | 服务器（timer 调） | 3 次失败重启后端、磁盘告警 | `sudo bash .../healthcheck.sh` |
| `deploy/ops/lib.sh` | — | 共享变量与函数（被 source） | — |

---

## 11. 验收清单（18 条）

- [ ] 1. `http://43.143.72.12/` 返回 200，且是 blog-web 首页（`curl -I`）。
- [ ] 2. `http://43.143.72.12/api/health` 返回 `{"code":0,...}`。
- [ ] 3. 刷新前端子路由（如 `/articles/<id>`）不 404（SPA `try_files` 生效）。
- [ ] 4. `/assets/` 下静态资源 200，且响应头有较长 `Cache-Control`/`Expires`。
- [ ] 5. `/robots.txt`、`/sitemap.xml`、`/rss.xml` 返回 200 且内容来自后端。
- [ ] 6. 公网访问 `/admin/` 返回 403（不允许直连）。
- [ ] 7. SSH 隧道下 `/admin/` 可打开、可登录、刷新子路由不 404。
- [ ] 8. 公网访问 `/api/admin/...` 返回 403。
- [ ] 9. 登录接口连打会命中限流（429，`api_login 6r/m`）。
- [ ] 10. 访客写接口（评论/留言/友链/访问/点赞）能写入，且连打会 429（`api_write 2r/s`）。
- [ ] 11. 上传图片/文件成功，文件落到 `/var/www/luna-blog/data/uploads`，可直接访问 `/uploads/...`。
- [ ] 12. 超过 12MB 的上传返回 413（`client_max_body_size 12m`）。
- [ ] 13. `systemctl is-active luna-blog nginx mysql` 均为 active，`systemctl is-enabled luna-blog` 为 enabled。
- [ ] 14. `systemctl list-timers 'luna-blog-*'` 能看到 healthcheck（约 60s）与 backup（03:30）。
- [ ] 15. `/var/www/luna-blog/backups/` 有 db/uploads/SHA256SUMS，`sha256sum -c` 通过。
- [ ] 16. 恢复演练成功：演练库表数 16、`user` 表行数可读；演练库已按需清理。
- [ ] 17. 权限核对：`ls -ld /var/www/luna-blog/{src,releases,data/data/uploads,secrets,backups}` 与 §1.2 一致；`secrets/*.txt` 为 `root:luna-blog 640`。
- [ ] 18. 安全基线：`ufw status` 仅 22/80/443；SSH 禁密码登录；fail2ban 运行；`current` 软链指向最新版本且 `rollback.sh` 可列出 ≥2 个版本。

---

## 附录 A：发布版本目录结构

```
/var/www/luna-blog/releases/
├── 20261126-2145/          # 旧版本（保留最近 5 个）
├── 20261126-2244/          # 当前版本
│   ├── web/                # blog-web dist 内容（index.html、assets/…）
│   └── admin/              # blog-admin dist 内容（base=/admin/）
├── ROLLBACK.log            # 每次 rollback.sh 追加一行
└── .backup.lock            # 备份并发锁（在 backups/ 下）
```

## 附录 B：待验证项汇总

1. 线上 `luna-blog.service` 的完整内容（以 `systemctl cat luna-blog` 为准）。
2. 限流 zone / upstream 是否已在其它 nginx 配置中定义（`nginx -T | grep -E 'limit_req_zone|luna_blog_api'`）。
3. `deploy` 账号的 sudoers 文件名与授权范围（`/etc/sudoers.d/`）。
4. 本机 MySQL root 认证方式（影响 §2.3 是否需要 `sudo mysql`）。
5. `blog-server/.env` 的完整变量集合（以 `src/config/index.js` 的 zod schema 为准）。
6. MySQL 慢查询配置路径（`/etc/mysql/mysql.conf.d/` 在不同发行版/版本可能不同）。

> 性能与缓存：`docker/nginx.conf` 为 `/uploads/live2d/` 单独开了一年的强缓存（`immutable`）并启用 `gzip_static`。
> 因此提交模型时需要同时放一份 `furina.moc3.gz`（`gzip -9 -c furina.moc3 > furina.moc3.gz`），否则浏览器仍会下 15MB 原文件（功能正常，只是慢）。
> 换模型后如果沿用同名文件，请改文件名或让用户强刷，避免旧缓存命中。
