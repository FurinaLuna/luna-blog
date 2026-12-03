#!/usr/bin/env bash
# =============================================================================
# https-cert.sh - 为 furinaluna.top 签发/续期 Let's Encrypt 证书（edge 架构）
#
# 用法：
#   sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh          # 自动判断签发/续期
#   sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh --renew  # 只续期（timer 用）
#
# 说明：
#   * 覆盖域名：furinaluna.top / www / myadmin / cli（可用 LUNA_CERT_DOMAINS 覆盖）
#   * 全部走 webroot：edge 容器的 80 端口把 /.well-known/acme-challenge/ 指向
#     data/certbot，因此签发/续期都不需要停容器、不中断站点
#   * 证书落在 /var/www/luna-blog/secrets/letsencrypt，compose 以只读方式挂进 edge
#   * 刷新由 edge 容器 reload nginx 完成（不依赖任何站点容器是否在跑）
# =============================================================================
set -euo pipefail

ROOT="${LUNA_ROOT:-/var/www/luna-blog}"
DOMAIN="${LUNA_DOMAIN:-furinaluna.top}"
# 主站 + 后台 + FurinaIndex（证书 SAN 要覆盖全部子域，否则浏览器会报不匹配）
DOMAINS="${LUNA_CERT_DOMAINS:-$DOMAIN www.$DOMAIN myadmin.$DOMAIN cli.$DOMAIN}"
EMAIL="${LUNA_CERT_EMAIL:-furinalunaz@gmail.com}"
CERT_DIR="$ROOT/secrets/letsencrypt"
WEBROOT="$ROOT/data/certbot"
IMAGE="${CERTBOT_IMAGE:-certbot/certbot:latest}"
EDGE_CONTAINER="${LUNA_EDGE_CONTAINER:-luna-blog-edge-1}"
MODE="${1:-auto}"

log() { printf "[cert %s] %s\n" "$(date +%H:%M:%S)" "$*"; }

mkdir -p "$CERT_DIR" "$WEBROOT"
# 证书目录只有 root 能读，webroot 需要给 edge 只读挂载
chmod 755 "$CERT_DIR" "$WEBROOT" 2>/dev/null || true

docker_certbot() {
  docker run --rm \
    -v "$CERT_DIR:/etc/letsencrypt" \
    -v "$WEBROOT:/var/www/certbot" \
    "$IMAGE" "$@"
}

reload_edge() {
  if docker inspect -f '{{.State.Running}}' "$EDGE_CONTAINER" >/dev/null 2>&1; then
    if docker exec "$EDGE_CONTAINER" nginx -t >/dev/null 2>&1; then
      docker exec "$EDGE_CONTAINER" nginx -s reload >/dev/null 2>&1 && log "edge nginx reloaded"
    else
      log "warning: nginx -t failed inside $EDGE_CONTAINER, skipping reload"
    fi
  else
    log "edge container not running, skip reload"
  fi
}

if [[ -f "$CERT_DIR/live/$DOMAIN/fullchain.pem" ]]; then
  log "certificate exists, renewing via webroot"
  docker_certbot renew --webroot -w /var/www/certbot --quiet || log "renew reported nothing to do / failed (see above)"
else
  if [[ "$MODE" == "--renew" ]]; then
    log "no certificate yet, nothing to renew"
    exit 0
  fi
  log "no certificate yet, issuing via webroot (site stays online)"
  # shellcheck disable=SC2046
  docker_certbot certonly --webroot -w /var/www/certbot \
    $(for d in $DOMAINS; do printf -- "-d %s " "$d"; done) \
    --email "$EMAIL" --agree-tos --non-interactive --expand --keep-until-expiring
fi

reload_edge
log "done: $CERT_DIR/live/$DOMAIN"
