<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Refresh, Search } from '@element-plus/icons-vue'
import PageHeader from '@/components/PageHeader.vue'
import EmptyState from '@/components/EmptyState.vue'
import { getVisitorLog } from '@/api/visits'
import type { VisitDailyPoint, VisitorLogData } from '@/api/visits'

const loading = ref(false)
const data = ref<VisitorLogData | null>(null)

const query = reactive({
  days: 14,
  limit: 20,
  page: 1,
  keyword: '',
})

const summaryCards = computed(() => {
  const summary = data.value?.summary
  return [
    { label: '总访问量', value: summary?.pv ?? 0, hint: '建站至今' },
    { label: '总访客数', value: summary?.uv ?? 0, hint: '按访客哈希去重' },
    { label: '今日访问', value: summary?.todayPv ?? 0, hint: '自然日 00:00 起' },
    { label: '今日访客', value: summary?.todayUv ?? 0, hint: '自然日 00:00 起' },
  ]
})

const daily = computed<VisitDailyPoint[]>(() => data.value?.daily ?? [])
const maxDaily = computed(() => Math.max(1, ...daily.value.map((item) => item.pv)))
const topPaths = computed(() => data.value?.topPaths ?? [])
const maxPathCount = computed(() => Math.max(1, ...topPaths.value.map((item) => item.count)))

function barHeight(value: number): string {
  const ratio = Math.round((value / maxDaily.value) * 100)
  return `${Math.max(value > 0 ? 4 : 2, ratio)}%`
}

function pathWidth(value: number): string {
  return `${Math.max(6, Math.round((value / maxPathCount.value) * 100))}%`
}

async function load(): Promise<void> {
  loading.value = true
  try {
    data.value = await getVisitorLog({
      days: query.days,
      limit: query.limit,
      offset: (query.page - 1) * query.limit,
      keyword: query.keyword.trim(),
    })
  } finally {
    loading.value = false
  }
}

function search(): void {
  query.page = 1
  void load()
}

function resetKeyword(): void {
  query.keyword = ''
  search()
}

function onSizeChange(size: number): void {
  query.limit = size
  query.page = 1
  void load()
}

onMounted(load)
</script>

<template>
  <div class="page">
    <el-card shadow="never" class="admin-card">
      <template #header>
        <PageHeader
          title="访客日志"
          description="记录每次页面访问的时间、路径与设备；IP 只保存哈希前缀，不存明文"
        >
          <el-select v-model="query.days" size="small" style="width: 110px" @change="search">
            <el-option :value="7" label="近 7 天" />
            <el-option :value="14" label="近 14 天" />
            <el-option :value="30" label="近 30 天" />
          </el-select>
          <el-button :icon="Refresh" :loading="loading" @click="load">刷新</el-button>
        </PageHeader>
      </template>

      <div v-loading="loading" class="visitor-body">
        <div class="stat-grid">
          <div v-for="card in summaryCards" :key="card.label" class="stat-card">
            <p class="stat-card__label">{{ card.label }}</p>
            <p class="stat-card__value">{{ card.value.toLocaleString() }}</p>
            <p class="stat-card__hint">{{ card.hint }}</p>
          </div>
        </div>

        <div class="visitor-columns">
          <section class="panel-block">
            <header class="panel-block__header">
              <span>访问趋势</span>
              <span class="panel-block__hint">柱状：PV / 圆点：UV</span>
            </header>
            <div v-if="daily.length" class="chart">
              <div
                v-for="item in daily"
                :key="item.date"
                class="chart__col"
                :title="`${item.date} · PV ${item.pv} · UV ${item.uv}`"
              >
                <div class="chart__bars">
                  <span class="chart__bar" :style="{ height: barHeight(item.pv) }" />
                  <span class="chart__dot" :style="{ bottom: barHeight(item.uv) }" />
                </div>
                <span class="chart__label">{{ item.date.slice(5) }}</span>
              </div>
            </div>
            <EmptyState v-else title="暂无访问数据" description="站点被访问后这里会出现趋势" />
          </section>

          <section class="panel-block">
            <header class="panel-block__header">
              <span>热门路径（近 7 天）</span>
            </header>
            <div v-if="topPaths.length" class="path-list">
              <div v-for="item in topPaths" :key="item.path" class="path-item">
                <div class="path-item__row">
                  <code class="path-item__path">{{ item.path }}</code>
                  <span class="path-item__count">{{ item.count }}</span>
                </div>
                <div class="path-item__bar" :style="{ width: pathWidth(item.count) }" />
              </div>
            </div>
            <EmptyState v-else title="暂无数据" description="近 7 天还没有访问记录" />
          </section>
        </div>

        <section class="panel-block panel-block--table">
          <header class="panel-block__header">
            <span>最近访问</span>
            <div class="panel-block__actions">
              <el-input
                v-model="query.keyword"
                size="small"
                clearable
                placeholder="按路径筛选，如 /article"
                style="width: 200px"
                @keyup.enter="search"
                @clear="resetKeyword"
              />
              <el-button size="small" :icon="Search" @click="search">筛选</el-button>
            </div>
          </header>

          <el-table :data="data?.recent ?? []" row-key="id" border style="width: 100%">
            <el-table-column prop="time" label="时间" width="170" />
            <el-table-column label="访问路径" min-width="220">
              <template #default="{ row }">
                <code class="path-text">{{ row.path }}</code>
              </template>
            </el-table-column>
            <el-table-column label="来源页" min-width="180">
              <template #default="{ row }">
                <span class="muted clamp-1">{{ row.referer || '直接访问' }}</span>
              </template>
            </el-table-column>
            <el-table-column label="访客指纹" width="140">
              <template #default="{ row }">
                <code class="muted">{{ row.visitor }}</code>
              </template>
            </el-table-column>
            <el-table-column prop="device" label="设备" width="150" />
            <template #empty>
              <EmptyState title="暂无访问记录" description="有人访问站点后这里会出现日志" />
            </template>
          </el-table>

          <div class="pager">
            <el-pagination
              v-model:current-page="query.page"
              :page-size="query.limit"
              :total="data?.total ?? 0"
              :page-sizes="[20, 50, 100]"
              layout="total, sizes, prev, pager, next"
              background
              @current-change="load"
              @size-change="onSizeChange"
            />
          </div>
        </section>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.visitor-body {
  display: flex;
  flex: 1;
  flex-direction: column;
  gap: 16px;
  min-height: 0;
  overflow: auto;
  padding-right: 4px;
}

.stat-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(160px, 1fr));
  gap: 12px;
}

.stat-card {
  border: 1px solid var(--el-border-color-lighter);
  border-radius: 12px;
  padding: 14px 16px;
  background: var(--el-fill-color-lighter);
}

.stat-card__label {
  margin: 0;
  font-size: 12px;
  color: var(--el-text-color-secondary);
}

.stat-card__value {
  margin: 6px 0 2px;
  font-size: 24px;
  font-weight: 600;
  line-height: 1.1;
  font-variant-numeric: tabular-nums;
}

.stat-card__hint {
  margin: 0;
  font-size: 11px;
  color: var(--el-text-color-placeholder);
}

.visitor-columns {
  display: grid;
  grid-template-columns: minmax(0, 1.6fr) minmax(0, 1fr);
  gap: 16px;
}

@media (max-width: 960px) {
  .visitor-columns {
    grid-template-columns: minmax(0, 1fr);
  }
}

.panel-block {
  border: 1px solid var(--el-border-color-lighter);
  border-radius: 12px;
  padding: 14px 16px;
  background: var(--el-fill-color-lighter);
}

.panel-block--table {
  padding-bottom: 8px;
}

.panel-block__header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-bottom: 12px;
  font-size: 14px;
  font-weight: 600;
}

.panel-block__hint {
  font-size: 12px;
  font-weight: 400;
  color: var(--el-text-color-secondary);
}

.panel-block__actions {
  display: flex;
  align-items: center;
  gap: 8px;
}

.chart {
  display: flex;
  align-items: flex-end;
  gap: 6px;
  height: 150px;
  padding-top: 8px;
}

.chart__col {
  flex: 1;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 6px;
  min-width: 0;
}

.chart__bars {
  position: relative;
  width: 100%;
  height: 120px;
  display: flex;
  align-items: flex-end;
  justify-content: center;
}

.chart__bar {
  width: 60%;
  max-width: 26px;
  border-radius: 4px 4px 0 0;
  background: linear-gradient(180deg, rgba(255, 255, 255, 0.42), rgba(255, 255, 255, 0.12));
  border: 1px solid rgba(255, 255, 255, 0.18);
  transition: height 0.2s ease;
}

.chart__dot {
  position: absolute;
  left: 50%;
  width: 6px;
  height: 6px;
  margin-left: -3px;
  border-radius: 50%;
  background: #7fd3ff;
  box-shadow: 0 0 0 2px rgba(127, 211, 255, 0.25);
}

.chart__label {
  font-size: 11px;
  color: var(--el-text-color-secondary);
  white-space: nowrap;
}

.path-list {
  display: flex;
  flex-direction: column;
  gap: 10px;
}

.path-item__row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}

.path-item__path {
  font-size: 12px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.path-item__count {
  font-size: 12px;
  color: var(--el-text-color-secondary);
  font-variant-numeric: tabular-nums;
}

.path-item__bar {
  height: 4px;
  border-radius: 999px;
  background: linear-gradient(90deg, rgba(127, 211, 255, 0.9), rgba(127, 211, 255, 0.25));
}

.path-text {
  font-size: 12px;
  color: var(--el-text-color-regular);
}

.muted {
  color: var(--el-text-color-secondary);
  font-size: 12px;
}

.clamp-1 {
  display: block;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.pager {
  display: flex;
  justify-content: flex-end;
  margin-top: 12px;
}
</style>
