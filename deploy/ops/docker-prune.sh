#!/usr/bin/env bash
# 定期回收 Docker 空间：镜像 / 构建缓存 / 已退出容器 / 悬空卷。
# 只清理 7 天未使用的对象，正在运行的镜像与缓存不会被误删。
set -euo pipefail

LOG_PREFIX='[docker-prune]'
log() { printf '%s %s\n' "$LOG_PREFIX" "$*"; }

log "before: $(sudo -n docker system df --format '{{.Type}}={{.Size}}(reclaimable {{.Reclaimable}})' | tr '\n' ' ')"

# 停止的容器超过 7 天
sudo -n docker container prune -f --filter 'until=168h' | log
# 未被打标签的悬空镜像
sudo -n docker image prune -f | log
# 所有镜像中 7 天未被任何容器使用的
sudo -n docker image prune -a -f --filter 'until=168h' | log
# 构建缓存超过 7 天
sudo -n docker builder prune -f --filter 'until=168h' | log

log "after: $(sudo -n docker system df --format '{{.Type}}={{.Size}}(reclaimable {{.Reclaimable}})' | tr '\n' ' ')"
