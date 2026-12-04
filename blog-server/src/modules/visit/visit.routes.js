import { adminAuth } from '../../middleware/auth.js'
import * as controller from './visit.controller.js'
import * as adminController from './visit.admin.controller.js'

/**
 * 访问统计路由：前台上报 + 管理端只读日志。
 * @param {import('@koa/router')} router
 */
export function registerVisitRoutes(router) {
  router.post('/api/visit', controller.handleVisit)
  router.get('/api/admin/visits', adminAuth, adminController.handleAdminOverview)
}
