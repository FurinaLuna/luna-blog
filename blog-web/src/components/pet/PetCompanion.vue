<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useSiteStore } from '@/stores/site'

/**
 * Live2D 桌宠：只在后台开启且配置了模型地址后才加载。
 * - 懒加载：首屏空闲后才 import oh-my-live2d（含 Cubism Core，体积较大），避免拖慢首屏
 * - 模型文件（.moc3 与贴图，约 16MB）不放仓库，由后台配置的地址从服务器拉取并浏览器缓存
 * - 首次加载较慢，右下角给一个「正在赶来」的小提示，加载完自动消失
 * - 台词支持 {self}（自称）与 {user}（访客称呼）占位符，由后台站点配置决定
 * - 可拖动：位置存 localStorage（每个访客各自记住），后台可关闭拖动
 */
const site = useSiteStore()

const READY_KEY = 'luna-pet-ready'
const POS_KEY = 'luna-pet-pos'
const showLoading = ref(false)
const loadingText = computed(() => `${(site.config?.petSelfName ?? '').trim() || '芙芙'}正在赶来…（首次加载约 16MB，之后会缓存）`)

let staged = false
let stageScheduled = false
let tipTimer: number | null = null

const DEFAULT_TIPS = [
  '今天也要开心哦～',
  '写代码累了，就抬头看看水吧',
  '{user}，要一起去看歌剧吗？',
  '这个站点，也有{self}的一份哦',
]

const WELCOME_TIPS = {
  daybreak: '天亮了，早安～',
  morning: '上午好，记得喝口水',
  noon: '中午了，去吃点东西吧',
  afternoon: '下午好，别坐太久',
  dusk: '傍晚了，今天也辛苦啦',
  night: '晚上好，今天过得怎么样？',
  lateNight: '夜深了，早点休息哦',
  weeHours: '这么晚还不睡吗？当心熬夜掉头发',
}

function petUrl(): string {
  return (site.config?.petModelUrl ?? '').trim()
}

function fillLine(text: string): string {
  const self = (site.config?.petSelfName ?? '').trim() || '芙芙'
  const user = (site.config?.petUserTitle ?? '').trim() || '你'
  return text.replaceAll('{self}', self).replaceAll('{user}', user)
}

function customTips(): string[] {
  return (site.config?.petTips ?? '')
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean)
    .map(fillLine)
}

function idleMessages(): string[] {
  const tips = customTips()
  return tips.length > 0 ? tips : DEFAULT_TIPS.map(fillLine)
}

function welcomeMessages(): Record<string, string> {
  const out: Record<string, string> = {}
  for (const [key, value] of Object.entries(WELCOME_TIPS)) out[key] = fillLine(value)
  return out
}

function canStage(): boolean {
  if (!site.config?.petEnabled || !petUrl()) return false
  if (!site.config.petMobile && window.matchMedia('(max-width: 767px)').matches) return false
  return !staged
}

function stopTip(): void {
  if (tipTimer !== null) {
    window.clearTimeout(tipTimer)
    tipTimer = null
  }
  showLoading.value = false
}

function readPos(): { x: number; y: number } | null {
  try {
    const raw = window.localStorage.getItem(POS_KEY)
    if (!raw) return null
    const parsed = JSON.parse(raw) as { x?: unknown; y?: unknown }
    if (typeof parsed.x !== 'number' || typeof parsed.y !== 'number') return null
    return { x: parsed.x, y: parsed.y }
  } catch {
    return null
  }
}

function savePos(x: number, y: number): void {
  try {
    window.localStorage.setItem(POS_KEY, JSON.stringify({ x: Math.round(x), y: Math.round(y) }))
  } catch {
    /* ignore */
  }
}

/** 找到 oh-my-live2d 生成的舞台元素（canvas 的容器） */
function findStage(): HTMLElement | null {
  const stage = document.querySelector<HTMLElement>('#oml2d-stage')
  if (stage) return stage
  const canvas = document.querySelector<HTMLCanvasElement>('#oml2d-canvas, canvas')
  return canvas?.parentElement ?? null
}

function clamp(x: number, y: number, w: number, h: number): { x: number; y: number } {
  const margin = 8
  return {
    x: Math.min(Math.max(margin, x), Math.max(margin, window.innerWidth - w - margin)),
    y: Math.min(Math.max(margin, y), Math.max(margin, window.innerHeight - h - margin)),
  }
}

function place(stage: HTMLElement, x: number, y: number): void {
  stage.style.animation = 'none'
  stage.style.transform = 'none'
  stage.style.position = 'fixed'
  stage.style.left = `${x}px`
  stage.style.top = `${y}px`
  stage.style.right = 'auto'
  stage.style.bottom = 'auto'
  stage.style.zIndex = '1900'
}

/** 位置：优先访客拖动过的位置，否则按后台配置的停靠方向计算 */
function applyInitialPosition(stage: HTMLElement): void {
  const box = stage.getBoundingClientRect()
  const saved = readPos()
  if (saved) {
    const next = clamp(saved.x, saved.y, box.width, box.height)
    place(stage, next.x, next.y)
    return
  }
  const dock = site.config?.petDock === 'left' ? 'left' : 'right'
  const y = window.innerHeight - box.height - 8
  const x = dock === 'left' ? 8 : window.innerWidth - box.width - 16
  const next = clamp(x, y, box.width, box.height)
  place(stage, next.x, next.y)
}

function enableDrag(stage: HTMLElement): void {
  if (stage.dataset.petDrag === '1') return
  stage.dataset.petDrag = '1'
  stage.style.touchAction = 'none'

  let dragging = false
  let moved = false
  let startX = 0
  let startY = 0
  let originX = 0
  let originY = 0

  stage.addEventListener('pointerdown', (event: PointerEvent) => {
    if (event.button !== 0) return
    const box = stage.getBoundingClientRect()
    dragging = true
    moved = false
    startX = event.clientX
    startY = event.clientY
    originX = box.left
    originY = box.top
    stage.style.cursor = 'grabbing'
    stage.setPointerCapture(event.pointerId)
  })

  stage.addEventListener('pointermove', (event: PointerEvent) => {
    if (!dragging) return
    const dx = event.clientX - startX
    const dy = event.clientY - startY
    if (!moved && Math.abs(dx) + Math.abs(dy) < 4) return
    moved = true
    const box = stage.getBoundingClientRect()
    const next = clamp(originX + dx, originY + dy, box.width, box.height)
    place(stage, next.x, next.y)
    event.preventDefault()
  })

  const finish = (): void => {
    if (!dragging) return
    dragging = false
    stage.style.cursor = 'grab'
    const box = stage.getBoundingClientRect()
    if (moved) savePos(box.left, box.top)
  }

  stage.addEventListener('pointerup', finish)
  stage.addEventListener('pointercancel', finish)
  stage.style.cursor = 'grab'
}

/** 轮询舞台 canvas：尺寸就绪说明模型已经开始渲染 */
function watchStageReady(): void {
  const deadline = Date.now() + 120000
  const tick = (): void => {
    const stage = findStage()
    const canvas = stage?.querySelector<HTMLCanvasElement>('canvas')
    if (stage && canvas && canvas.width > 0 && canvas.height > 0) {
      stopTip()
      try {
        window.localStorage.setItem(READY_KEY, '1')
      } catch {
        /* ignore */
      }
      if (site.config?.petDraggable !== false) {
        applyInitialPosition(stage)
        enableDrag(stage)
      }
      return
    }
    if (Date.now() > deadline) {
      stopTip()
      return
    }
    tipTimer = window.setTimeout(tick, 800)
  }
  tick()
}

async function stage(): Promise<void> {
  if (!canStage()) return
  staged = true
  const url = petUrl()
  const scale = typeof site.config?.petScale === 'number' ? site.config.petScale : 0.2
  try {
    const { loadOml2d } = await import('oh-my-live2d')
    loadOml2d({
      models: [{ path: url, scale, position: [0, 40], volume: 0 }],
      mobileDisplay: Boolean(site.config?.petMobile),
      dockedPosition: site.config?.petDock === 'left' ? 'left' : 'right',
      menus: { disable: true },
      statusBar: { disable: true },
      tips: {
        idleTips: {
          interval: 45000,
          message: idleMessages(),
        },
        welcomeTips: {
          message: {
            daybreak: welcomeMessages().daybreak,
            morning: welcomeMessages().morning,
            noon: welcomeMessages().noon,
            afternoon: welcomeMessages().afternoon,
            dusk: welcomeMessages().dusk,
            night: welcomeMessages().night,
            lateNight: welcomeMessages().lateNight,
            weeHours: welcomeMessages().weeHours,
          },
        },
      },
    })
    watchStageReady()
  } catch (error) {
    staged = false
    stopTip()
    console.warn('[luna-pet] 桌宠加载失败', error)
  }
}

function schedule(): void {
  if (stageScheduled || !canStage()) return
  stageScheduled = true
  window.setTimeout(() => {
    stageScheduled = false
    if (!canStage()) return
    let ready = false
    try {
      ready = window.localStorage.getItem(READY_KEY) === '1'
    } catch {
      /* ignore */
    }
    if (!ready) showLoading.value = true
    void stage()
  }, 2000)
}

function onResize(): void {
  const stage = findStage()
  if (!stage || site.config?.petDraggable === false) return
  const box = stage.getBoundingClientRect()
  const next = clamp(box.left, box.top, box.width, box.height)
  place(stage, next.x, next.y)
}

onMounted(() => {
  schedule()
  window.addEventListener('resize', onResize)
  watch(
    () => [site.config?.petEnabled, site.config?.petModelUrl] as const,
    () => schedule(),
  )
})

onBeforeUnmount(() => {
  stopTip()
  window.removeEventListener('resize', onResize)
})
</script>

<template>
  <Transition name="page">
    <div v-if="showLoading" class="pet-loading" role="status">{{ loadingText }}</div>
  </Transition>
</template>

<style scoped>
.pet-loading {
  position: fixed;
  right: 18px;
  bottom: 18px;
  z-index: 1999;
  max-width: 260px;
  padding: 8px 14px;
  border-radius: 999px;
  background: var(--card-bg);
  box-shadow: var(--card-box-shadow);
  color: var(--text-2);
  font-size: 12px;
  line-height: 1.4;
  pointer-events: none;
}
</style>
