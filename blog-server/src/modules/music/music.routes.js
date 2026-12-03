import { Readable } from 'node:stream'

/**
 * 音频流代理：部分平台的播放直链是 http，HTTPS 页面直接播放会被浏览器按混合内容拦截。
 * 前端在 https 下把 http 音源换成 /api/music/stream?url=...，由服务端拉流后回传。
 *
 * 安全：只允许已知音乐 CDN 主机，避免被当成任意 SSRF 跳板。
 */
const ALLOWED_SUFFIXES = [
  'injahow.cn',
  'music.126.net',
  'tc.qq.com',
  'qqmusic.qq.com',
  'migu.cn',
  'kugou.com',
  'kuwo.cn',
  'bilivideo.com',
]

/**
 * 只放行白名单主机的 http/https 地址。
 * @param {string} raw
 * @returns {URL | null}
 */
function parseAllowed(raw) {
  let url
  try {
    url = new URL(raw)
  } catch {
    return null
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return null
  const host = url.hostname.toLowerCase()
  const ok = ALLOWED_SUFFIXES.some((suffix) => host === suffix || host.endsWith(`.${suffix}`))
  return ok ? url : null
}

/**
 * @param {import('@koa/router')} router
 */
export function registerMusicRoutes(router) {
  router.get('/api/music/stream', async (ctx) => {
    const url = parseAllowed(String(ctx.query.url ?? ''))
    if (!url) {
      ctx.status = 400
      ctx.body = { code: 400, message: '不支持的音频地址' }
      return
    }

    /** @type {Record<string, string>} */
    const headers = {}
    const range = ctx.headers.range
    if (typeof range === 'string') headers.range = range

    let upstream
    try {
      upstream = await fetch(url, { headers, redirect: 'follow' })
    } catch {
      ctx.status = 502
      ctx.body = { code: 502, message: '音频源暂时不可用' }
      return
    }

    if (!upstream.ok && upstream.status !== 206) {
      ctx.status = 502
      ctx.body = { code: 502, message: `音频源返回 ${upstream.status}` }
      return
    }

    ctx.status = upstream.status
    ctx.set('Content-Type', upstream.headers.get('content-type') || 'audio/mpeg')
    const passthrough = [
      ['Content-Length', 'content-length'],
      ['Content-Range', 'content-range'],
      ['Accept-Ranges', 'accept-ranges'],
      ['Last-Modified', 'last-modified'],
      ['ETag', 'etag'],
    ]
    for (const [header, source] of passthrough) {
      const value = upstream.headers.get(source)
      if (value) ctx.set(header, value)
    }
    ctx.set('Cache-Control', 'public, max-age=3600')
    ctx.set('X-Content-Type-Options', 'nosniff')

    ctx.body = upstream.body ? Readable.fromWeb(upstream.body) : null
  })
}
