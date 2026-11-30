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

/** 状态 -> 模型参数；与后台「表情状态」勾选项一一对应 */
const STATE_PARAMS: Record<string, string> = {
  star: 'ParamExp_Eye_StarEye',
  heart: 'ParamExp_Effect_Heart',
  tearful: 'ParamExp_Effect_Tearful',
  take: 'ParamExp_Effect_Take',
  speechless: 'ParamExp_Effect_Speechless',
  smile: 'ParamExp_Mouth_WeiXiao',
}

const ALL_STATES = Object.keys(STATE_PARAMS)

/** 菜单里显示的表情名 */
const STATE_LABELS: Record<string, string> = {
  star: '星星眼',
  heart: '比心',
  tearful: '委屈',
  take: '生气',
  speechless: '无语',
  smile: '微笑',
}

const ROTATE_KEY = 'luna-pet-rotate'

const rotateOn = ref(site.config?.petStateRotate !== false)

function readRotateOverride(): boolean | null {
  try {
    const raw = window.localStorage.getItem(ROTATE_KEY)
    if (raw === '1') return true
    if (raw === '0') return false
  } catch {
    /* ignore */
  }
  return null
}

function rotationEnabled(): boolean {
  const override = readRotateOverride()
  if (override !== null) return override
  return site.config?.petStateRotate !== false
}

/** 菜单里点某个表情：立刻摆一个，并记住访客自己的轮换开关 */
function triggerState(key: string): void {
  const model = petModel()
  const id = STATE_PARAMS[key]
  if (!model || !id) return
  const core = model.internalModel.coreModel
  if (activeExpression) {
    for (const old of activeExpression.ids) setParam(core, old, 0)
  }
  setParam(core, id, 1)
  activeExpression = { ids: [id], until: performance.now() + 2600 }
}

function toggleRotate(): void {
  const next = !rotateOn.value
  rotateOn.value = next
  try {
    window.localStorage.setItem(ROTATE_KEY, next ? '1' : '0')
  } catch {
    /* ignore */
  }
  if (next) startRotation()
  else stopRotation()
}

function enabledStates(): string[] {
  const list = site.config?.petStates
  if (!Array.isArray(list)) return ALL_STATES
  const picked = list.filter((key) => typeof key === 'string' && key in STATE_PARAMS)
  return picked.length > 0 ? picked : ALL_STATES
}

function pickState(): string | null {
  const list = enabledStates()
  if (list.length === 0) return null
  return list[Math.floor(Math.random() * list.length)]
}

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

let tipsTheme = ''

/** oh-my-live2d 的气泡在舞台内部，scoped 样式选择器拼不了 html.dark，用 data 属性同步主题 */
function syncTipsTheme(): void {
  const next = document.documentElement.classList.contains('dark') ? 'dark' : 'light'
  const el = document.querySelector<HTMLElement>('#oml2d-tips')
  if (!el || tipsTheme === next) return
  tipsTheme = next
  el.dataset.lunaTheme = next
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
    applyOutfit(core)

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
    syncTipsTheme()
    placeMenu()
    resetExpression(now)
  }
  aliveFrame = window.requestAnimationFrame(tickAlive)
}

let rotateTimer: number | null = null

/** 空闲时按后台设定的间隔自己换表情，让她看起来「有情绪」 */
function startRotation(): void {
  stopRotation()
  if (!rotationEnabled()) return
  const interval = Math.min(600, Math.max(30, Number(site.config?.petStateInterval) || 120))
  rotateTimer = window.setInterval(() => {
    if (document.hidden || dragging) return
    const model = petModel()
    if (!model || activeExpression) return
    const state = pickState()
    const id = state ? STATE_PARAMS[state] : null
    if (!id) return
    setParam(model.internalModel.coreModel, id, 1)
    activeExpression = { ids: [id], until: performance.now() + 4200 }
  }, interval * 1000)
}

function stopRotation(): void {
  if (rotateTimer !== null) {
    window.clearInterval(rotateTimer)
    rotateTimer = null
  }
}

function startAlive(): void {
  if (aliveFrame !== null) return
  aliveFrame = window.requestAnimationFrame(tickAlive)
  startRotation()
}

function stopAlive(): void {
  stopRotation()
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
  const state = pickState()
  const id = state ? STATE_PARAMS[state] : null
  if (!id) return
  setParam(core, id, 1)
  activeExpression = { ids: [id], until: performance.now() + 2400 }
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

/* ---------------- 装扮菜单：底座 / 桌面摆件 / 猫耳（只存访客浏览器） ---------------- */

const OUTFIT_KEY = 'luna-pet-outfit'
const TABLE_ITEMS = [
  { key: 'none', label: '不放', param: '' },
  { key: 'duck', label: '小鸭子', param: 'ParamObj_TableObj_Duck' },
  { key: 'oculii', label: '水神瞳', param: 'ParamObj_TableObj_Oculii' },
  { key: 'slim', label: '史莱姆', param: 'ParamObj_TableObj_Slim' },
  { key: 'rough', label: '纠缠之源', param: 'ParamObj_TableObj_Rough' },
  { key: 'hippocampi', label: '小海马', param: 'ParamObj_TableObj_Hippocampi' },
]

interface OutfitState {
  base: 'bubble' | 'table'
  item: string
  catEar: boolean
}

const DEFAULT_OUTFIT: OutfitState = { base: 'bubble', item: 'none', catEar: false }

const outfit = ref<OutfitState>({ ...DEFAULT_OUTFIT })
const menuOpen = ref(false)
const petReady = ref(false)
const fabPos = ref({ x: 0, y: 0 })
const menuPos = ref({ x: 0, y: 0 })

function adminOutfit(): OutfitState {
  const cfg = site.config
  const item = typeof cfg?.petOutfitItem === 'string' ? cfg.petOutfitItem : 'none'
  return {
    base: cfg?.petOutfitBase === 'table' ? 'table' : 'bubble',
    item: TABLE_ITEMS.some((it) => it.key === item) ? item : 'none',
    catEar: cfg?.petOutfitCatEar === true,
  }
}

function readOutfit(): OutfitState {
  const fallback = adminOutfit()
  try {
    const raw = window.localStorage.getItem(OUTFIT_KEY)
    if (!raw) return fallback
    const parsed = JSON.parse(raw) as Partial<OutfitState>
    return {
      base: parsed.base === 'table' ? 'table' : parsed.base === 'bubble' ? 'bubble' : fallback.base,
      item: TABLE_ITEMS.some((it) => it.key === parsed.item) ? String(parsed.item) : fallback.item,
      catEar: typeof parsed.catEar === 'boolean' ? parsed.catEar : fallback.catEar,
    }
  } catch {
    return fallback
  }
}

function saveOutfit(): void {
  try {
    window.localStorage.setItem(OUTFIT_KEY, JSON.stringify(outfit.value))
  } catch {
    /* ignore */
  }
}

function applyOutfit(core: PetCoreModel): void {
  const o = outfit.value
  setParam(core, 'ParamObj_Table_Default', o.base === 'table' ? 1 : 0)
  for (const it of TABLE_ITEMS) {
    if (it.param) setParam(core, it.param, o.base === 'table' && o.item === it.key ? 1 : 0)
  }
  setParam(core, 'ParamObj_Ear_CatEar', o.catEar ? 1 : 0)
}

let lastStageKey = ''

/** 按钮与菜单跟随舞台（拖动、窗口缩放、舞台重建都会重新定位） */
function placeMenu(force = false): void {
  const stage = findStage()
  if (!stage) return
  const box = stage.getBoundingClientRect()
  const key = [box.left, box.top, box.width, box.height].map((n) => Math.round(n)).join(',')
  if (!force && key === lastStageKey) return
  lastStageKey = key
  const fabSize = 30
  // 按钮挂在舞台外侧（左右都行），始终跟着她走；两边都贴边时退回内侧
  const leftX = box.left - fabSize - 6
  const rightX = box.right + 6
  const fabX = leftX >= 8 ? leftX : rightX + fabSize <= window.innerWidth - 8 ? rightX : box.left + 4
  fabPos.value = {
    x: Math.min(Math.max(8, fabX), window.innerWidth - fabSize - 8),
    y: Math.min(Math.max(8, box.top + 4), window.innerHeight - fabSize - 8),
  }
  const menuW = 216
  const menuH = 436
  const openLeft = fabPos.value.x > window.innerWidth / 2
  let mx = openLeft ? fabPos.value.x - menuW - 8 : fabPos.value.x + fabSize + 8
  mx = Math.min(Math.max(8, mx), window.innerWidth - menuW - 8)
  let my = fabPos.value.y - 8
  my = Math.min(Math.max(8, my), window.innerHeight - menuH - 8)
  menuPos.value = { x: mx, y: my }
}

function toggleMenu(): void {
  menuOpen.value = !menuOpen.value
  if (menuOpen.value) placeMenu(true)
}

function pickBase(base: 'bubble' | 'table'): void {
  outfit.value = { ...outfit.value, base }
  saveOutfit()
}

function pickItem(item: string): void {
  outfit.value = { ...outfit.value, item }
  saveOutfit()
}

function toggleCatEar(): void {
  outfit.value = { ...outfit.value, catEar: !outfit.value.catEar }
  saveOutfit()
}

function onDocumentMenuClick(event: MouseEvent): void {
  if (!menuOpen.value) return
  const target = event.target as Element | null
  if (target?.closest?.('.pet-menu') || target?.closest?.('.pet-fab')) return
  menuOpen.value = false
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
      petReady.value = true
      outfit.value = readOutfit()
      rotateOn.value = rotationEnabled()
      placeMenu()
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
      models: [{ path: url, scale, position: [0, 0], volume: 0 }],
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
  document.addEventListener('click', onDocumentMenuClick, true)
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
  document.removeEventListener('click', onDocumentMenuClick, true)
  stopAlive()
  disableDrag()
})
</script>

<template>
  <Transition name="page">
    <div v-if="showLoading" class="pet-loading" role="status">{{ loadingText }}</div>
  </Transition>

  <button
    v-if="petReady"
    class="pet-fab"
    :style="{ left: fabPos.x + 'px', top: fabPos.y + 'px' }"
    :aria-expanded="menuOpen"
    title="给她换个装扮"
    @click.stop="toggleMenu"
  >
    <span aria-hidden="true">🎀</span>
  </button>

  <Transition name="page">
    <div
      v-if="menuOpen"
      class="pet-menu"
      :style="{ left: menuPos.x + 'px', top: menuPos.y + 'px' }"
      @click.stop
    >
      <div class="pet-menu__title">装扮</div>

      <div class="pet-menu__row">
        <span class="pet-menu__label">底座</span>
        <button
          class="pet-menu__chip"
          :class="{ 'is-on': outfit.base === 'bubble' }"
          @click="pickBase('bubble')"
        >
          水泡
        </button>
        <button
          class="pet-menu__chip"
          :class="{ 'is-on': outfit.base === 'table' }"
          @click="pickBase('table')"
        >
          水面桌
        </button>
      </div>

      <template v-if="outfit.base === 'table'">
        <div class="pet-menu__label pet-menu__label--block">桌面摆件</div>
        <div class="pet-menu__chips">
          <button
            v-for="it in TABLE_ITEMS"
            :key="it.key"
            class="pet-menu__chip"
            :class="{ 'is-on': outfit.item === it.key }"
            @click="pickItem(it.key)"
          >
            {{ it.label }}
          </button>
        </div>
      </template>

      <div class="pet-menu__label pet-menu__label--block">表情</div>
      <div class="pet-menu__chips">
        <button
          v-for="key in enabledStates()"
          :key="key"
          class="pet-menu__chip"
          @click="triggerState(key)"
        >
          {{ STATE_LABELS[key] ?? key }}
        </button>
      </div>

      <div class="pet-menu__row">
        <span class="pet-menu__label">自动轮换</span>
        <button class="pet-menu__chip" :class="{ 'is-on': rotateOn }" @click="toggleRotate">
          {{ rotateOn ? '开' : '关' }}
        </button>
      </div>

      <div class="pet-menu__row pet-menu__row--top">
        <span class="pet-menu__label">猫耳</span>
        <button
          class="pet-menu__chip"
          :class="{ 'is-on': outfit.catEar }"
          @click="toggleCatEar"
        >
          {{ outfit.catEar ? '已戴上' : '戴上' }}
        </button>
      </div>

      <p class="pet-menu__hint">设置只保存在你的浏览器里</p>
    </div>
  </Transition>
</template>

<style scoped>
.pet-fab {
  position: fixed;
  z-index: 2001;
  display: grid;
  place-items: center;
  width: 30px;
  height: 30px;
  padding: 0;
  border: 1px solid rgb(255 255 255 / 45%);
  border-radius: 50%;
  background: rgb(22 34 48 / 72%);
  box-shadow: 0 6px 16px rgb(9 30 52 / 35%);
  color: #fff;
  font-size: 14px;
  line-height: 1;
  cursor: pointer;
  opacity: 0.55;
  backdrop-filter: blur(8px);
  transition:
    opacity 0.2s ease,
    transform 0.2s ease;
}

.pet-fab:hover {
  opacity: 1;
  transform: translateY(-1px);
}

.pet-menu {
  position: fixed;
  z-index: 2002;
  width: 216px;
  padding: 12px 14px 10px;
  border: 1px solid rgb(255 255 255 / 16%);
  border-radius: 14px;
  background: rgb(18 28 40 / 92%);
  box-shadow: 0 16px 36px rgb(6 18 32 / 45%);
  color: #e8f2ff;
  font-size: 12px;
  backdrop-filter: blur(12px);
}

.pet-menu__title {
  margin-bottom: 8px;
  font-size: 12px;
  font-weight: 600;
  letter-spacing: 0.6px;
  opacity: 0.85;
}

.pet-menu__row {
  display: flex;
  align-items: center;
  gap: 6px;
  margin-bottom: 8px;
}

.pet-menu__row--top {
  margin-top: 2px;
}

.pet-menu__label {
  min-width: 34px;
  color: rgb(232 242 255 / 62%);
}

.pet-menu__label--block {
  display: block;
  margin: 2px 0 6px;
}

.pet-menu__chips {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-bottom: 8px;
}

.pet-menu__chip {
  padding: 4px 9px;
  border: 1px solid rgb(255 255 255 / 18%);
  border-radius: 999px;
  background: rgb(255 255 255 / 6%);
  color: inherit;
  font-size: 12px;
  cursor: pointer;
  transition:
    background 0.16s ease,
    border-color 0.16s ease;
}

.pet-menu__chip:hover {
  background: rgb(255 255 255 / 12%);
}

.pet-menu__chip.is-on {
  border-color: #58b0fc;
  background: rgb(88 176 252 / 26%);
  color: #eaf6ff;
}

.pet-menu__hint {
  margin: 6px 0 0;
  color: rgb(232 242 255 / 45%);
  font-size: 11px;
}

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

<!-- 气泡属于 oh-my-live2d 生成的节点，scoped 里用 :global 会连伪元素一起编译坏，所以单独放一个非 scoped 的 style -->
<style>
#oml2d-tips {
  top: auto !important;
  bottom: calc(100% + 10px) !important;
  left: 50% !important;
  width: auto !important;
  min-width: 150px !important;
  max-width: 230px !important;
  height: auto !important;
  max-height: none !important;
  min-height: 0 !important;
  padding: 10px 15px !important;
  border-radius: 15px !important;
  border: 1px solid rgb(255 255 255 / 62%) !important;
  background: linear-gradient(155deg, rgb(88 176 252 / 96%), rgb(56 176 222 / 96%)) !important;
  box-shadow:
    0 10px 26px rgb(9 30 52 / 38%),
    inset 0 1px 0 rgb(255 255 255 / 45%) !important;
  color: #fff !important;
  font-size: 13px !important;
  font-weight: 500 !important;
  line-height: 1.7 !important;
  letter-spacing: 0.2px !important;
  text-shadow: 0 1px 2px rgb(6 26 44 / 35%) !important;
  backdrop-filter: blur(6px) !important;
  filter: none !important;
  transform: none !important;
  overflow: visible !important;
}

#oml2d-tips::after {
  content: '';
  position: absolute;
  left: 50%;
  bottom: -7px;
  width: 12px;
  height: 12px;
  margin-left: -6px;
  border-radius: 2px;
  background: rgb(56 176 222 / 96%);
  border-right: 1px solid rgb(255 255 255 / 62%);
  border-bottom: 1px solid rgb(255 255 255 / 62%);
  transform: rotate(45deg);
}

#oml2d-tips-content {
  -webkit-line-clamp: 4 !important;
}

#oml2d-tips[data-luna-theme='light'] {
  background: linear-gradient(155deg, rgb(255 255 255 / 97%), rgb(236 246 255 / 97%)) !important;
  border-color: rgb(88 176 252 / 40%) !important;
  color: #16405f !important;
  text-shadow: none !important;
  box-shadow:
    0 12px 28px rgb(32 78 120 / 18%),
    inset 0 1px 0 #fff !important;
}

#oml2d-tips[data-luna-theme='light']::after {
  background: rgb(250 253 255 / 97%);
  border-color: rgb(88 176 252 / 40%);
}

@media (max-width: 767px) {
  #oml2d-tips {
    max-width: 190px !important;
    padding: 8px 12px !important;
    font-size: 12px !important;
  }
}
</style>
