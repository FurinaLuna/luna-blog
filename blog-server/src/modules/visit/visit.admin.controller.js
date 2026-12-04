import { z } from 'zod'
import { ok } from '../../core/response.js'
import { parseInput } from '../../core/validate.js'
import * as service from './visit.admin.service.js'

/** GET /api/admin/visits 的查询参数 */
const querySchema = z.object({
  days: z.coerce.number().int().min(1).max(90).default(14),
  limit: z.coerce.number().int().min(1).max(100).default(20),
  offset: z.coerce.number().int().min(0).default(0),
  keyword: z.string().trim().max(60).default(''),
})

/**
 * GET /api/admin/visits
 * 返回总量、近 N 天趋势、热门路径与最近访问分页列表。
 */
export async function handleAdminOverview(ctx) {
  const query = parseInput(querySchema, ctx.query)
  const data = await service.getVisitorLog(query)

  ok(ctx, data)
}
