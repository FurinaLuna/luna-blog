#!/usr/bin/env bash
# =============================================================================
# docker-release.sh - switch the Docker stack to a given image tag
#
# Usage (on the server, as root):
#   sudo bash /var/www/luna-blog/src/deploy/ops/docker-release.sh <tag>
#
# Behaviour:
#   1. write images.env (API_IMAGE / WEB_IMAGE) for the given tag
#   2. docker compose pull api web
#   3. docker compose up -d api web
#   4. wait for /api/health; on failure restore the previous images.env
#
# Registry: ghcr.io, images must be pulled after `docker login ghcr.io`.
# Everything is atomic per service: if `up -d` fails, previous tag is restored.
# =============================================================================
set -euo pipefail

APP_ROOT="${APP_ROOT:-/var/www/luna-blog}"
TAG="${1:-}"
REGISTRY_OWNER="${REGISTRY_OWNER:-furinaluna}"
# 解耦后公网 80 由 edge 接管（会 301 到 https），健康检查走 web 容器的隧道端口
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8080/api/health}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-60}"

if [[ -z "$TAG" ]]; then
  echo "usage: $0 <tag>" >&2
  exit 2
fi
if [[ ! "$TAG" =~ ^[0-9A-Za-z._-]+$ ]]; then
  echo "invalid tag: $TAG" >&2
  exit 2
fi

cd "$APP_ROOT"

COMPOSE_ENV="compose.env"
IMAGES_ENV="images.env"

api_image="ghcr.io/${REGISTRY_OWNER}/luna-blog-api:${TAG}"
web_image="ghcr.io/${REGISTRY_OWNER}/luna-blog-web:${TAG}"

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }

prev_images="$(cat "$IMAGES_ENV" 2>/dev/null || true)"

restore_prev() {
  if [[ -n "$prev_images" ]]; then
    log "rolling back images.env to previous tag set"
    printf '%s\n' "$prev_images" > "$IMAGES_ENV"
    docker compose --env-file "$COMPOSE_ENV" --env-file "$IMAGES_ENV" up -d api web || true
  fi
}

cleanup_on_error() {
  local code=$?
  if (( code != 0 )); then
    log "release failed (exit $code)"
    restore_prev
  fi
  rm -f "$IMAGES_ENV.tmp"
}
trap cleanup_on_error EXIT

cat > "$IMAGES_ENV.tmp" <<EOF
API_IMAGE=${api_image}
WEB_IMAGE=${web_image}
EOF
mv "$IMAGES_ENV.tmp" "$IMAGES_ENV"

# GHCR may answer 403/denied for a freshly pushed tag while the package version
# is still being propagated. Tags are unique per build, so an image that already
# exists locally is the right one: skip the pull for it and only retry what is missing.
pull_one() {
  local image="$1"
  if docker image inspect "$image" >/dev/null 2>&1; then
    log "image already present locally: $image"
    return 0
  fi
  local attempt=1
  local max=6
  until docker pull "$image"; do
    if (( attempt >= max )); then
      log "pull failed for $image after ${attempt} attempts (registry auth or propagation?)"
      return 1
    fi
    local delay=$(( attempt * 10 ))
    log "pull failed for $image (attempt ${attempt}/${max}); retrying in ${delay}s"
    sleep "$delay"
    attempt=$(( attempt + 1 ))
  done
  return 0
}

log "pulling: $api_image / $web_image"
pull_one "$api_image" || exit 1
pull_one "$web_image" || exit 1
log "images ready (tag $TAG)"

log "recreating api + web"
docker compose --env-file "$COMPOSE_ENV" --env-file "$IMAGES_ENV" up -d api web

log "waiting for health: $HEALTH_URL"
waited=0
while (( waited < HEALTH_TIMEOUT )); do
  if curl -fsS --max-time 3 -o /dev/null "$HEALTH_URL" 2>/dev/null; then
    log "health OK after ${waited}s (tag $TAG)"
    trap - EXIT
    exit 0
  fi
  sleep 2
  waited=$((waited + 2))
done

log "health check timed out after ${HEALTH_TIMEOUT}s"
exit 1
