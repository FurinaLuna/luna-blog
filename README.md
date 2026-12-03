# Luna Blog · FurinaLuna

> 三端分离的个人博客：阅读端 + 管理后台 + Koa API。Docker Compose 部署，`git push` 即发布。

<p>
  <a href="https://github.com/FurinaLuna/luna-blog/actions/workflows/deploy-docker.yml">
    <img alt="Deploy" src="https://github.com/FurinaLuna/luna-blog/actions/workflows/deploy-docker.yml/badge.svg" />
  </a>
  <img alt="Vue" src="https://img.shields.io/badge/Vue-3.5-42b883?logo=vue.js&logoColor=white" />
  <img alt="Koa" src="https://img.shields.io/badge/Koa-3-33333d?logo=koa&logoColor=white" />
  <img alt="MySQL" src="https://img.shields.io/badge/MySQL-8.0-4479a1?logo=mysql&logoColor=white" />
  <img alt="Docker" src="https://img.shields.io/badge/Docker-Compose-2496ed?logo=docker&logoColor=white" />
  <img alt="License" src="https://img.shields.io/badge/License-MIT-blue" />
</p>

**在线** <https://furinaluna.top> · **后台** <https://myadmin.furinaluna.top/admin/> · **运维手册** [docs/ops/RUNBOOK.md](docs/ops/RUNBOOK.md)

![首页](docs/screenshots/home-hero.png)

## 功能

**阅读端**

- 文章：Markdown 渲染、代码高亮与行号、目录、阅读时长、相关推荐
- 归档时间轴、分类与标签聚合、全文搜索
- 留言板：弹幕与卡片双模式；评论区免登录（昵称 + 邮箱）
- 相册、说说、友链、资源导航、关于页
- 深浅色主题、响应式（390px 起）、音乐唱片球、Live2D 桌宠（可拖动 / 换装，移动端默认关闭）

**管理后台**

- 文章 CRUD + Markdown 编辑器（Mermaid / KaTeX / 图片裁剪）
- 评论、留言、友链审核；分类、标签、相册、说说、资源管理
- 站点配置：TDK、页面横幅、资料卡、社交链接、音乐源、桌宠、页脚（ICP / 公安备案号）
- 访问统计（PV / UV）、通知中心

**服务端**

- JWT 登录 + bcrypt 密码；首次登录强制改密，改密后旧 token 失效
- 全站限流（通用 / 写操作 / 登录）、上传类型与大小校验、zod 请求校验、统一响应与错误码

**SEO / GEO**

- 每页独立 TDK、canonical、OG / Twitter、JSON-LD（`BlogPosting`、`BreadcrumbList`、`WebSite`、`ProfilePage`）
- 每页唯一 `H1`；图片 `alt` + 非首屏懒加载
- `/sitemap.xml`（含封面）、`/llms.txt`、`/md/<id>`（Markdown 直出）、`/robots.txt` 放行 17 个 AI 爬虫

## 技术栈

| 层 | 技术 |
| --- | --- |
| 前台 `blog-web` | Vue 3.5 · Vite 8 · TypeScript · Vue Router 5 · Pinia 4 · Element Plus 2.14 · Tailwind CSS 4 · md-editor-v3 7 · vue3-danmaku · oh-my-live2d |
| 后台 `blog-admin` | 同一前端基座 + highlight.js · KaTeX · Mermaid · Cropper.js · Screenfull |
| 服务端 `blog-server` | Node.js ≥ 22.12 · Koa 3 · @koa/router 15 · Sequelize 6 · mysql2 · zod 4 · JWT · bcryptjs |
| 数据 | MySQL 8.0（utf8mb4，Docker 命名卷持久化） |
| 部署 | Docker Compose（edge / web / api / db）· Nginx · GitHub Actions · GHCR · systemd 定时备份与健康检查 |

## 架构

```mermaid
flowchart LR
  B[浏览器] -->|443| E["edge 容器<br/>Nginx 按域名分发"]
  E -->|furinaluna.top / www / myadmin| W["web 容器<br/>静态资源 + /api 反代"]
  W -->|/api| P["api 容器<br/>Koa + Sequelize :3000"]
  P --> D[("db 容器<br/>MySQL 8.0 · mysql-data")]
  P --> U[("uploads<br/>宿主目录挂载")]
  W -->|/uploads 只读| U
```

- `edge` 独占公网 80 / 443，按域名把请求分给博客（`web`）或其他子项目；`web` 只监听 `127.0.0.1:8080`（SSH 隧道入口），公网无法直接访问。
- 后台不暴露在公网路径上，只走 `myadmin.furinaluna.top`（可再加 IP 白名单）或 SSH 隧道。
- 数据库与上传目录都是持久化卷 / 宿主目录，重建容器不丢数据；备份用容器内 `mysqldump`。

## 目录结构

```text
luna-blog/
├── blog-web/                 # 阅读端
│   ├── src/api/              # 请求封装与类型
│   ├── src/components/       # 公共组件（页头、目录、评论、音乐球、桌宠…）
│   ├── src/views/            # 页面（首页 / 文章 / 归档 / 分类 / 相册 / 留言 / 关于…）
│   ├── src/utils/seo.ts      # TDK / OG / JSON-LD / canonical 统一出口
│   └── src/styles/           # 全局样式、暗色与移动端适配
├── blog-admin/               # 管理后台
├── blog-server/              # Koa API
│   ├── src/modules/          # article / comment / album / seo / site / visit …
│   ├── src/middleware/       # 鉴权、限频、错误处理、上传
│   └── scripts/              # 初始化数据库、自检
├── docker/                   # Dockerfile、Nginx 配置、环境变量样例
├── deploy/                   # compose、edge 入口配置、发布/备份脚本、systemd 单元
├── docs/                     # API、设计、运维手册、原型
└── .github/workflows/        # 构建镜像 + 自动发布
```

## 本地运行

要求：Node.js ≥ 22.12、pnpm ≥ 10、MySQL 8.0。

```bash
pnpm -C blog-web install
pnpm -C blog-admin install
pnpm -C blog-server install

cp blog-server/.env.example blog-server/.env   # 改 DB_*、JWT_SECRET、ADMIN_*
pnpm -C blog-server run db:init                # 建库建表 + 管理员 + 示例数据

pnpm -C blog-server start    # API   http://localhost:3000
pnpm -C blog-web dev         # 前台  http://localhost:5173
pnpm -C blog-admin dev       # 后台  http://localhost:5174
```

前台通过 Vite 代理访问 `/api`，默认指向 `http://127.0.0.1:3000`。

## 部署

服务器只需 Docker Engine + Compose。目录布局：

```text
/var/www/luna-blog/
├── docker-compose.yml   # 来自 deploy/docker-compose.yml
├── compose.env          # MYSQL_ROOT_PASSWORD / DB_* / 网络与端口
├── api.env              # 来自 docker/api.env.example
├── data/uploads/        # 上传文件（bind）
├── secrets/             # Let's Encrypt 证书、凭据
└── src/                 # 仓库源码（构建上下文与运维脚本）
```

发布流水线（`.github/workflows/deploy-docker.yml`）：

1. `push` 到 `main`（前端 / 后端 / Docker 相关路径）
2. buildx 构建并推送 `ghcr.io/furinaluna/luna-blog-{web,api}:<日期-序号>`
3. SSH 到服务器执行 `deploy/ops/docker-release.sh`：写镜像 tag → `compose pull`（本地已有则跳过）→ `up -d` → 健康检查
4. 健康检查失败自动回滚到上一镜像；历史镜像保留，回滚只需指定旧 tag

运维：每日 `03:30` 备份数据库与上传目录；每分钟健康检查，异常自动重启 `api` / `web`。证书由 certbot 自动续期（webroot，无需停服）。细节见 [运维手册](docs/ops/RUNBOOK.md)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [docs/API.md](docs/API.md) | 公开 / 管理接口、字段与错误码 |
| [docs/DESIGN.md](docs/DESIGN.md) | 视觉与交互设计、组件约定、主题变量 |
| [docs/ops/RUNBOOK.md](docs/ops/RUNBOOK.md) | 生产形态、发布回滚、备份恢复、故障排查 |
| [docs/PROJECT-REVIEW.md](docs/PROJECT-REVIEW.md) | 项目评审与整改记录 |
| [docs/PROTOTYPE-web.md](docs/PROTOTYPE-web.md) · [PROTOTYPE-admin.md](docs/PROTOTYPE-admin.md) | 前台 / 后台原型说明 |

## License

[MIT](LICENSE) © 2024-2026 FurinaLuna
