import dayjs from 'dayjs'
import { Op, QueryTypes } from 'sequelize'
import { sequelize } from '../../db/index.js'
import { Visit } from '../../db/models/index.js'

/** 趋势默认天数 */
const DEFAULT_DAYS = 14
const MAX_DAYS = 90
/** 最近访问条数上限，避免一次拉太多 */
const MAX_LIMIT = 100
const DEFAULT_LIMIT = 20
/** 路径排行统计窗口（天） */
const TOP_PATH_DAYS = 7
const TOP_PATH_SIZE = 8

/**
 * 把 URL 编码的路径还原成可读形式（中文标签页等）；解析失败时保留原文。
 * @param {string} value
 */
function decodePath(value) {
  const path = String(value ?? '') || '/'
  try {
    return decodeURI(path)
  } catch {
    return path
  }
}

/**
 * 把 UA 粗粒度解析成可读文案（不引入依赖，够用即可）。
 * @param {string} ua
 */
function describeUserAgent(ua) {
  const value = String(ua ?? '')
  if (!value) return '未知设备'

  let browser = '其他浏览器'
  if (/Edg\//i.test(value)) browser = 'Edge'
  else if (/OPR\/|Opera/i.test(value)) browser = 'Opera'
  else if (/Firefox\//i.test(value)) browser = 'Firefox'
  else if (/MicroMessenger/i.test(value)) browser = '微信'
  else if (/CriOS|Chrome\//i.test(value)) browser = 'Chrome'
  else if (/Safari\//i.test(value)) browser = 'Safari'
  else if (/curl|wget|python|go-http|okhttp/i.test(value)) browser = '脚本'

  let os = '未知系统'
  if (/Windows NT/i.test(value)) os = 'Windows'
  else if (/Mac OS X|Macintosh/i.test(value)) os = 'macOS'
  else if (/Android/i.test(value)) os = 'Android'
  else if (/iPhone|iPad|iPod/i.test(value)) os = 'iOS'
  else if (/Linux/i.test(value)) os = 'Linux'

  const bot = /bot|spider|crawler|slurp|bingpreview|headlesschrome/i.test(value)
  if (bot) return `${browser} · 爬虫`

  return `${browser} · ${os}`
}

/**
 * 最近访问列表（含分页与路径模糊筛选）。
 * @param {{ limit?: number, offset?: number, keyword?: string }} params
 */
export async function listRecentVisits({ limit = DEFAULT_LIMIT, offset = 0, keyword = '' } = {}) {
  const safeLimit = Math.min(Math.max(Number(limit) || DEFAULT_LIMIT, 1), MAX_LIMIT)
  const safeOffset = Math.max(Number(offset) || 0, 0)
  const keywordValue = String(keyword ?? '').trim().slice(0, 60)

  const where = keywordValue ? { path: { [Op.like]: `%${keywordValue}%` } } : undefined

  const { count, rows } = await Visit.findAndCountAll({
    where,
    order: [['id', 'DESC']],
    limit: safeLimit,
    offset: safeOffset,
  })

  return {
    total: Number(count ?? 0),
    list: rows.map((row) => {
      const data = row.get({ plain: true })
      return {
        id: Number(data.id),
        time: dayjs(data.createdAt).format('YYYY-MM-DD HH:mm:ss'),
        path: decodePath(data.path),
        referer: data.referer || '',
        visitor: String(data.ipHash ?? '').slice(0, 12),
        device: describeUserAgent(data.userAgent),
      }
    }),
  }
}

/**
 * 总量、今日量与按天趋势。
 * @param {number} days
 */
export async function loadVisitOverview(days = DEFAULT_DAYS) {
  const safeDays = Math.min(Math.max(Number(days) || DEFAULT_DAYS, 1), MAX_DAYS)
  const since = dayjs().startOf('day').subtract(safeDays - 1, 'day').toDate()
  const todayStart = dayjs().startOf('day').toDate()
  const topSince = dayjs().startOf('day').subtract(TOP_PATH_DAYS - 1, 'day').toDate()

  const [totals, dailyRows, topPathRows] = await Promise.all([
    sequelize.query(
      `SELECT
         COUNT(*) AS pv,
         COUNT(DISTINCT ip_hash) AS uv,
         SUM(CASE WHEN created_at >= :todayStart THEN 1 ELSE 0 END) AS todayPv,
         COUNT(DISTINCT CASE WHEN created_at >= :todayStart THEN ip_hash END) AS todayUv
       FROM visit`,
      { replacements: { todayStart }, type: QueryTypes.SELECT },
    ),
    sequelize.query(
      `SELECT DATE_FORMAT(created_at, '%Y-%m-%d') AS date,
              COUNT(*) AS pv,
              COUNT(DISTINCT ip_hash) AS uv
         FROM visit
        WHERE created_at >= :since
        GROUP BY DATE_FORMAT(created_at, '%Y-%m-%d')
        ORDER BY date ASC`,
      { replacements: { since }, type: QueryTypes.SELECT },
    ),
    sequelize.query(
      `SELECT path, COUNT(*) AS count
         FROM visit
        WHERE created_at >= :topSince
        GROUP BY path
        ORDER BY count DESC
        LIMIT ${TOP_PATH_SIZE}`,
      { replacements: { topSince }, type: QueryTypes.SELECT },
    ),
  ])

  const totalRow = totals[0] ?? {}
  const byDate = new Map(dailyRows.map((row) => [row.date, row]))
  const daily = []
  for (let index = safeDays - 1; index >= 0; index -= 1) {
    const date = dayjs().subtract(index, 'day').format('YYYY-MM-DD')
    const found = byDate.get(date)
    daily.push({
      date,
      pv: Number(found?.pv ?? 0),
      uv: Number(found?.uv ?? 0),
    })
  }

  return {
    summary: {
      pv: Number(totalRow.pv ?? 0),
      uv: Number(totalRow.uv ?? 0),
      todayPv: Number(totalRow.todayPv ?? 0),
      todayUv: Number(totalRow.todayUv ?? 0),
    },
    daily,
    topPaths: topPathRows.map((row) => ({ path: decodePath(row.path), count: Number(row.count ?? 0) })),
  }
}

/**
 * 后台「访客日志」页面的合并数据。
 * @param {{ limit?: number, offset?: number, keyword?: string, days?: number }} params
 */
export async function getVisitorLog(params = {}) {
  const [overview, recent] = await Promise.all([
    loadVisitOverview(params.days),
    listRecentVisits(params),
  ])

  return { ...overview, recent: recent.list, total: recent.total }
}
