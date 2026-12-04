import { http } from './http'

export interface VisitSummary {
  pv: number
  uv: number
  todayPv: number
  todayUv: number
}

export interface VisitDailyPoint {
  date: string
  pv: number
  uv: number
}

export interface VisitTopPath {
  path: string
  count: number
}

export interface VisitRecentItem {
  id: number
  time: string
  path: string
  referer: string
  visitor: string
  device: string
}

export interface VisitorLogData {
  summary: VisitSummary
  daily: VisitDailyPoint[]
  topPaths: VisitTopPath[]
  recent: VisitRecentItem[]
  total: number
}

export interface VisitorLogQuery {
  days?: number
  limit?: number
  offset?: number
  keyword?: string
}

/** 访客日志：总量、趋势、路径排行与最近访问（需管理员 token） */
export function getVisitorLog(params: VisitorLogQuery = {}): Promise<VisitorLogData> {
  return http.get<VisitorLogData>('/admin/visits', { params })
}
