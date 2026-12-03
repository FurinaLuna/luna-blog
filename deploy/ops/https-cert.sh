#!/usr/bin/env bash
# =============================================================================
# https-cert.sh - 为 furinaluna.top 签发/续期 Let's Encrypt 证书
#
# 用法：
#   sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh          # 自动判断签发/续期
#   sudo bash /var/www/luna-blog/src/deploy/ops/https-cert.sh --renew  # 只续期（timer 用）
#
# 说明：
#   * 覆盖域名：furinaluna.top / www.furinaluna.top / myadmin.furinaluna.top（可用 LUNA_CERT_DOMAINS 覆盖）
#   * 首次签发用 standalone 模式，会短暂停掉 web 容器（约 10-30 秒）占用 80 端口
#   * 之后的续期走 webroot：nginx 的 /.well-known/acme-challenge/ 直接读挂载目录，不中断服务
#   * 证书落在 /var/www/luna-blog/secrets/letsencrypt，compose 以只读方式挂进 web 容器
# =============================================================================
set -euo pipefail

ROOT="${LUNA_ROOT:-/var/www/luna-blog}"
DOMAIN="${LUNA_DOMAIN:-furinaluna.top}"
# 站点域名 + 后台专用域名（证书 SAN 要覆盖 myadmin，否则浏览器会报证书不匹配）
DOMAINS="${LUNA_CERT_DOMAINS:-$DOMAIN www.$DOMAIN myadmin.$DOMAIN}"
EMAIL="${LUNA_CERT_EMAIL:-furinalunaz@gmail.com}"
CERT_DIR="$ROOT/secrets/letsencrypt"
WEBROOT="$ROOT/data/certbot"
IMAGE="${CERTBOT_IMAGE:-certbot/certbot:latest}"
MODE="${1:-auto}"

log() { printf "[cert %s] %s\n" "$(date +%H:%M:%S)" "$*"; }

mkdir -p "$CERT_DIR" "$WEBROOT"

if [[ -f "$CERT_DIR/live/$DOMAIN/fullchain.pem" ]]; then
  log "certificate exists, renewing via webroot"
  docker run --rm \
    -v "$CERT_DIR:/etc/letsencrypt" \
    -v "$WEBROOT:/var/www/certbot" \
    "$IMAGE" renew --webroot -w /var/www/certbot --quiet
else
  if [[ "$MODE" == "--renew" ]]; then
    log "no certificate yet, nothing to renew"
    exit 0
  fi
  log "no certificate yet, issuing via standalone (web container paused briefly)"
  # 健康检查 timer 每分钟会把 web 拉起来抢回 80 端口，签发期间先停掉
  systemctl stop luna-blog-healthcheck-docker.timer >/dev/null 2>&1 || true
  docker stop luna-blog-web-1 >/dev/null 2>&1 || true
  trap 'docker start luna-blog-web-1 >/dev/null 2>&1 || true; systemctl start luna-blog-healthcheck-docker.timer >/dev/null 2>&1 || true' EXIT
  sleep 2
  docker run --rm -p 80:80 \
    -v "$CERT_DIR:/etc/letsencrypt" \
    "$IMAGE" certonly --standalone \
      $(for d in $DOMAINS; do printf -- "-d %s " "$d"; done) \
      --email "$EMAIL" --agree-tos --non-interactive --keep-until-expiring
  docker start luna-blog-web-1 >/dev/null 2>&1 || true
  systemctl start luna-blog-healthcheck-docker.timer >/dev/null 2>&1 || true
  trap - EXIT
fi

if docker exec luna-blog-web-1 nginx -t >/dev/null 2>&1; then
  docker exec luna-blog-web-1 nginx -s reload >/dev/null 2>&1 || true
  log "nginx reloaded"
else
  log "warning: nginx -t failed inside web container, skipping reload"
fi

log "done: $CERT_DIR/live/$DOMAIN"
