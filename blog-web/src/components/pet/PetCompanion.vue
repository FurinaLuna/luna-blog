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
 * - oh-my-live2d 会在加载过程中重建舞台节点，所以拖动用文档级事件委托，定位用 MutationObserver 跟随
 */
const site = useSiteStore()

const READY_KEY = 'luna-pet-ready'
const POS_KEY = 'luna-pet-pos'
const MARGIN = 8

const showLoading = ref(false)
const loadingText = computed(
  () =>
    `${(site.config?.petSelfName ?? '').trim() || '芙芙'}正在赶来…（首次加载约 16MB，之后会缓存）`,
)

let staged = false
let stageScheduled = false
let tipTimer: number | null = null
let readyTimer: number | null = null
let syncTimer: number | null = null
let observer: MutationObserver | null = null

/* ---------------- 让模型「活起来」：视线、眨眼、呼吸、点击反应 ---------------- */

interface PetCoreModel {
  getParameterIndex: (id: string) => number
  setParameterValueById: (id: string, value: number, weight?: number) => void
}

interface PetModel {
  internalModel: { coreModel: PetCoreModel }
}

const EXPRESSIONS: string[][] = [
  ['ParamExp_Eye_StarEye'],
  ['ParamExp_Effect_Heart'],
  ['ParamExp_Effect_Tearful'],
  ['ParamExp_Effect_Take'],
  ['ParamExp_Effect_Speechless'],
  ['ParamExp_Mouth_WeiXiao'],
]

let instRef: unknown = null
let aliveFrame: number | null = null
let aliveModel: PetModel | null = null
let validIds: Set<string> | null = null
let pointerTargetX = 0
let pointerTargetY = 0
let pointerSmoothX = 0
let pointerSmoothY = 0
let blinkStart = 0
let nextBlinkAt = 0
let activeExpression: { ids: string[]; until: number } | null = null
let lastDragMoved = false

function petModel(): PetModel | null {
  const models = (instRef as { models?: { model?: unknown } } | null)?.models
  const model = models?.model as PetModel | undefined
  const core = model?.internalModel?.coreModel
  return core ? model : null
}

function setParam(core: PetCoreModel, id: string, value: number): void {
  if (validIds && !validIds.has(id)) return
  const index = core.getParameterIndex(id)
  if (index < 0) {
    validIds?.add(id)
    if (!validIds) {
      validIds = new Set([id])
    } else {
      validIds.delete(id)
    }
    return
  }
  validIds?.add(id)
  core.setParameterValueById(id, value)
}

function resetExpression(now: number): void {
  const model = petModel()
  if (!model) return
  if (activeExpression && now >= activeExpression.until) {
    for (const id of activeExpression.ids) setParam(model.internalModel.coreModel, id, 0)
    activeExpression = null
  }
}

function tickAlive(now: number): void {
  const model = petModel() ?? aliveModel
  aliveModel = model
  if (model) {
    const core = model.internalModel.coreModel
    pointerSmoothX += (pointerTargetX - pointerSmoothX) * 0.08
    pointerSmoothY += (pointerTargetY - pointerSmoothY) * 0.08
    const sway = Math.sin(now / 1800) * 0.35
    setParam(core, 'AngleX', pointerSmoothX * 30)
    setParam(core, 'AngleY', pointerSmoothY * -18)
    setParam(core, 'AngleZ', sway)
    setParam(core, 'EyeBallX', pointerSmoothX * 0.9)
    setParam(core, 'EyeBallY', pointerSmoothY * -0.7)
    setParam(core, 'ParamBreath', (Math.sin(now / 1300) + 1) / 2)

    if (nextBlinkAt === 0) nextBlinkAt = now + 2200
    if (now >= nextBlinkAt && blinkStart === 0) {
      blinkStart = now
      nextBlinkAt = now + 2400 + Math.random() * 3600
    }
    if (blinkStart > 0) {
      const t = (now - blinkStart) / 140
      const open = t >= 1 ? 1 : Math.abs(Math.cos(t * Math.PI))
      setParam(core, 'EyeLOpen', open)
      setParam(core, 'EyeROpen', open)
      if (t >= 1) blinkStart = 0
    }
    resetExpression(now)
  }
  aliveFrame = window.requestAnimationFrame(tickAlive)
}

function startAlive(): void {
  if (aliveFrame !== null) return
  aliveFrame = window.requestAnimationFrame(tickAlive)
}

function stopAlive(): void {
  if (aliveFrame !== null) {
    window.cancelAnimationFrame(aliveFrame)
    aliveFrame = null
  }
  aliveModel = null
  validIds = null
  activeExpression = null
}

function reactToTap(): void {
  const model = petModel()
  if (!model) return
  const core = model.internalModel.coreModel
  if (activeExpression) {
    for (const id of activeExpression.ids) setParam(core, id, 0)
  }
  const ids = EXPRESSIONS[Math.floor(Math.random() * EXPRESSIONS.length)]
  for (const id of ids) setParam(core, id, 1)
  activeExpression = { ids, until: performance.now() + 2000 }
  const lines = idleMessages()
  if (lines.length) {
    const message = lines[Math.floor(Math.random() * lines.length)]
    ;(instRef as { tipsMessage?: (m: string, d: number, p: number) => void } | null)?.tipsMessage?.(
      message,
      3600,
      8,
    )
  }
}

function onDocumentPointerMove(event: PointerEvent): void {
  const stage = findStage()
  if (!stage) return
  const box = stage.getBoundingClientRect()
  const cx = box.left + box.width / 2
  const cy = box.top + box.height / 2
  const dx = Math.max(-1, Math.min(1, (event.clientX - cx) / (window.innerWidth * 0.45)))
  const dy = Math.max(-1, Math.min(1, (event.clientY - cy) / (window.innerHeight * 0.45)))
  pointerTargetX = dx
  pointerTargetY = dy
}

function onDocumentClick(event: MouseEvent): void {
  if (lastDragMoved) return
  const target = event.target as Element | null
  if (!target?.closest?.('#oml2d-stage')) return
  reactToTap()
}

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
  const canvas = document.querySelector<HTMLCanvasElement>('#oml2d-canvas')
  return canvas?.parentElement ?? null
}

function stageBox(stage: HTMLElement): { width: number; height: number } {
  return {
    width: stage.offsetWidth || Math.round(stage.getBoundingClientRect().width) || 400,
    height: stage.offsetHeight || Math.round(stage.getBoundingClientRect().height) || 440,
  }
}

function clamp(x: number, y: number, width: number, height: number): { x: number; y: number } {
  const maxX = Math.max(MARGIN, window.innerWidth - width - MARGIN)
  const maxY = Math.max(MARGIN, window.innerHeight - height - MARGIN)
  return {
    x: Math.min(Math.max(x, MARGIN), maxX),
    y: Math.min(Math.max(y, MARGIN), maxY),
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

/** 目标位置：访客拖过的位置优先，否则按后台配置的停靠方向贴边 */
function desiredPos(stage: HTMLElement): { x: number; y: number } {
  const { width, height } = stageBox(stage)
  const saved = readPos()
  if (saved) return clamp(saved.x, saved.y, width, height)
  const dock = site.config?.petDock === 'left' ? 'left' : 'right'
  const y = window.innerHeight - height - MARGIN
  const x = dock === 'left' ? MARGIN : window.innerWidth - width - MARGIN * 2
  return clamp(x, y, width, height)
}

function syncStage(): void {
  const stage = findStage()
  if (!stage || dragging) return
  const canvas = stage.querySelector<HTMLCanvasElement>('canvas')
  if (!canvas || canvas.width === 0) return
  const next = desiredPos(stage)
  place(stage, next.x, next.y)
}

function scheduleSync(): void {
  if (syncTimer !== null) return
  syncTimer = window.setTimeout(() => {
    syncTimer = null
    syncStage()
  }, 120)
}

let dragging = false
let moved = false
let startX = 0
let startY = 0
let originX = 0
let originY = 0
let dragStage: HTMLElement | null = null
let listenersBound = false

function onPointerDown(event: PointerEvent): void {
  if (event.button !== 0) return
  const target = event.target as Element | null
  const stage = target?.closest?.('#oml2d-stage') as HTMLElement | null
  if (!stage) return
  dragStage = stage
  dragging = true
  moved = false
  startX = event.clientX
  startY = event.clientY
  const box = stage.getBoundingClientRect()
  originX = box.left
  originY = box.top
  stage.style.cursor = 'grabbing'
}

function onPointerMove(event: PointerEvent): void {
  if (!dragging || !dragStage) return
  const dx = event.clientX - startX
  const dy = event.clientY - startY
  if (!moved && Math.abs(dx) + Math.abs(dy) < 4) return
  moved = true
  const { width, height } = stageBox(dragStage)
  const next = clamp(originX + dx, originY + dy, width, height)
  place(dragStage, next.x, next.y)
  event.preventDefault()
}

function onPointerUp(): void {
  if (!dragging) return
  dragging = false
  lastDragMoved = moved
  window.setTimeout(() => {
    lastDragMoved = false
  }, 0)
  if (dragStage) {
    dragStage.style.cursor = 'grab'
    if (moved) {
      const box = dragStage.getBoundingClientRect()
      savePos(box.left, box.top)
    }
  }
  dragStage = null
}

function enableDrag(): void {
  if (listenersBound) return
  listenersBound = true
  document.addEventListener('pointerdown', onPointerDown, true)
  document.addEventListener('pointermove', onPointerMove, true)
  document.addEventListener('pointerup', onPointerUp, true)
  document.addEventListener('pointercancel', onPointerUp, true)
}

function disableDrag(): void {
  if (!listenersBound) return
  listenersBound = false
  document.removeEventListener('pointerdown', onPointerDown, true)
  document.removeEventListener('pointermove', onPointerMove, true)
  document.removeEventListener('pointerup', onPointerUp, true)
  document.removeEventListener('pointercancel', onPointerUp, true)
  dragging = false
  dragStage = null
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
      if (site.config?.petDraggable !== false) enableDrag()
      syncStage()
      startAlive()
      return
    }
    if (Date.now() > deadline) {
      stopTip()
      return
    }
    readyTimer = window.setTimeout(tick, 800)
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
    instRef = loadOml2d({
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
          message: welcomeMessages(),
        },
      },
    })
    if (import.meta.env.DEV) {
      ;(window as unknown as { __lunaPet?: unknown }).__lunaPet = instRef
    }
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
  syncStage()
}

onMounted(() => {
  schedule()
  window.addEventListener('resize', onResize)
  document.addEventListener('pointermove', onDocumentPointerMove, { passive: true })
  document.addEventListener('click', onDocumentClick, true)
  observer = new MutationObserver(() => {
    if (!staged) return
    if (site.config?.petDraggable === false) disableDrag()
    scheduleSync()
  })
  observer.observe(document.body, { childList: true, subtree: true })
  watch(
    () => [site.config?.petEnabled, site.config?.petModelUrl] as const,
    () => schedule(),
  )
})

onBeforeUnmount(() => {
  stopTip()
  if (readyTimer !== null) window.clearTimeout(readyTimer)
  if (syncTimer !== null) window.clearTimeout(syncTimer)
  observer?.disconnect()
  observer = null
  window.removeEventListener('resize', onResize)
  document.removeEventListener('pointermove', onDocumentPointerMove)
  document.removeEventListener('click', onDocumentClick, true)
  stopAlive()
  disableDrag()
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
