#!/usr/bin/env bash
# =============================================================================
# server-build.sh — 在服务器上从源码包构建并热切换 Luna Blog（不经 GHCR）
#
# 设计原因：服务器到 GitHub / GHCR 的链路不稳定（git fetch 会被 reset，
# docker pull ghcr.io 偶发 denied/超时 20 分钟以上）。改为 CI 把 git archive
# 好的源码包 scp 上来，服务器本地 docker build，链路只需要 SSH 一条。
#
# 用法（CI 调用，root）：
#   bash server-build.sh <tag>            # tag 形如 20261210-1350-a1b2c3d
# 前置：源码包已上传到 /tmp/luna-src.tar.gz
#
# 行为：
#   1. 解包到 src.new，校验后**先切换 src**（compose 的 build context 是 ./src，
#      必须先把新代码放到位再 build，否则会用旧代码打出新 tag 的镜像）
#   2. 用新 tag 构建 api / web，校验镜像里确实是新 nginx 配置
#   3. up -d 后等 api healthy + /api/health code=0 + web healthy
#   4. 成功：写 images.env、清理旧镜像（每仓库保留最近 3 个）、删掉旧源码
#   5. 失败：源码与镜像都切回上一版，退出码 1（CI 会红）
# =============================================================================
set -euo pipefail

ROOT=/var/www/luna-blog
TAR=/tmp/luna-src.tar.gz
COMPOSE=(docker compose --env-file "$ROOT/compose.env" --env-file "$ROOT/images.env")
TAG="${1:-}"
if [[ -z "$TAG" ]]; then
  echo "usage: $0 <tag>" >&2
  exit 2
fi
if [[ ! -f "$TAR" ]]; then
  echo "FAIL: 源码包不存在：$TAR" >&2
  exit 2
fi

log() { printf '[server-build %s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }

cd "$ROOT"
PREV_API=$(awk -F= '/^API_IMAGE=/{print $2}' images.env | tail -1)
PREV_WEB=$(awk -F= '/^WEB_IMAGE=/{print $2}' images.env | tail -1)
log "previous: api=${PREV_API:-none} web=${PREV_WEB:-none}"

NEW_API="luna-blog-api:${TAG}"
NEW_WEB="luna-blog-web:${TAG}"

# ---- 1. 准备并切换源码 -------------------------------------------------------
rm -rf src.new
mkdir -p src.new
tar -xzf "$TAR" -C src.new
if [[ ! -f src.new/docker/web.Dockerfile ]]; then
  log "FAIL: 源码包内容不完整"
  rm -rf src.new
  exit 2
fi

restore_source() {
  if [[ -d src.prev ]]; then
    rm -rf src
    mv src.prev src
  fi
}

if [[ -d src ]]; then
  rm -rf src.prev
  mv src src.prev
fi
mv src.new src
log "source switched to tag ${TAG}"

# ---- 2. 构建（build context ./src 已是新代码）--------------------------------
log "build ${NEW_API} / ${NEW_WEB}"
if ! API_IMAGE="$NEW_API" WEB_IMAGE="$NEW_WEB" docker compose \
      --env-file compose.env --env-file images.env \
      -f docker-compose.yml build api web 2>&1 | tail -5; then
  log "FAIL: 镜像构建失败，恢复旧源码，线上不动"
  restore_source
  exit 1
fi

# 防止「用旧代码打出新 tag」：镜像里的 nginx 配置必须包含本次新增的 map。
if ! docker run --rm --entrypoint sh "$NEW_WEB" -c "grep -q 'luna_spa_ok' /etc/nginx/conf.d/default.conf" >/dev/null 2>&1; then
  log "FAIL: 新 web 镜像里没有最新 nginx 配置（构建上下文可能未切换），回滚"
  restore_source
  exit 1
fi
log "image content verified"

# ---- 3. 切换容器 -------------------------------------------------------------
API_IMAGE="$NEW_API" WEB_IMAGE="$NEW_WEB" "${COMPOSE[@]}" up -d --no-deps api web >/dev/null
log "containers recreated, waiting healthy"

ok=0
for _ in $(seq 1 36); do
  api_state=$(docker inspect luna-blog-api-1 --format '{{.State.Health.Status}}' 2>/dev/null || echo missing)
  web_state=$(docker inspect luna-blog-web-1 --format '{{.State.Health.Status}}' 2>/dev/null || echo missing)
  if [[ "$api_state" == "healthy" && "$web_state" == "healthy" ]] \
      && curl -fsS --max-time 5 http://127.0.0.1:8080/api/health 2>/dev/null | grep -q '"code":0'; then
    ok=1
    break
  fi
  sleep 5
done

# ---- 4. 结果处理 -------------------------------------------------------------
if [[ "$ok" == "1" ]]; then
  printf 'API_IMAGE=%s\nWEB_IMAGE=%s\n' "$NEW_API" "$NEW_WEB" > images.env
  log "OK: api=${NEW_API} web=${NEW_WEB}"
  rm -rf src.prev
  # 每个镜像仓库只保留最近 3 个 tag，避免磁盘无限增长
  for repo in luna-blog-api luna-blog-web; do
    docker images "$repo" --format '{{.Tag}} {{.CreatedAt}}' 2>/dev/null | sort -k2 -r | tail -n +4 | awk '{print $1}' | while read -r t; do
      [[ -n "$t" ]] && docker rmi "$repo:$t" >/dev/null 2>&1 || true
    done
  done
  exit 0
fi

log "FAIL: 健康检查未通过，回滚到上一版"
restore_source
if [[ -n "$PREV_API" && -n "$PREV_WEB" ]] \
    && docker image inspect "$PREV_API" >/dev/null 2>&1 \
    && docker image inspect "$PREV_WEB" >/dev/null 2>&1; then
  API_IMAGE="$PREV_API" WEB_IMAGE="$PREV_WEB" "${COMPOSE[@]}" up -d --no-deps api web >/dev/null || true
  log "rolled back to api=${PREV_API} web=${PREV_WEB}"
else
  log "previous images unavailable, containers left as-is"
fi
docker logs --tail 20 luna-blog-api-1 2>&1 || true
exit 1
