<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useSiteStore } from '@/stores/site'

/**
 * Live2D 桌宠：只在后台开启且配置了模型地址后才加载。
 * - 懒加载：首屏空闲后才 import oh-my-live2d（含 Cubism Core，体积较大），避免拖慢首屏
 * - 模型文件（.moc3 与贴图，约 16MB）不放仓库，由后台配置的地址从服务器拉取并浏览器缓存
 * - 首次加载较慢，右下角给一个「正在赶来」的小提示，加载完自动消失
 */
const site = useSiteStore()

const READY_KEY = 'luna-pet-ready'
const showLoading = ref(false)

let staged = false
let stageScheduled = false
let tipTimer: number | null = null

function petUrl(): string {
  return (site.config?.petModelUrl ?? '').trim()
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

/** 轮询舞台 canvas：尺寸就绪说明模型已经开始渲染 */
function watchStageReady(): void {
  const deadline = Date.now() + 120000
  const tick = (): void => {
    const canvas = document.querySelector<HTMLCanvasElement>('[class*="oml2d"] canvas, #oml2d-stage canvas')
    if (canvas && canvas.width > 0 && canvas.height > 0) {
      stopTip()
      try {
        window.localStorage.setItem(READY_KEY, '1')
      } catch {
        /* ignore */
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
      dockedPosition: 'right',
      menus: { disable: true },
      statusBar: { disable: true },
      tips: {
        idleTips: {
          interval: 45000,
          message: [
            '今天也要开心哦～',
            '写代码累了，就抬头看看水吧',
            '要一起去看歌剧吗？',
            '这个站点，也有我的一份哦',
          ],
        },
        welcomeTips: {
          message: {
            daybreak: '天亮了，早安～',
            morning: '上午好，记得喝口水',
            noon: '中午了，去吃点东西吧',
            afternoon: '下午好，别坐太久',
            dusk: '傍晚了，今天也辛苦啦',
            night: '晚上好，今天过得怎么样？',
            lateNight: '夜深了，早点休息哦',
            weeHours: '这么晚还不睡吗？当心熬夜掉头发',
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

onMounted(() => {
  schedule()
  watch(
    () => [site.config?.petEnabled, site.config?.petModelUrl] as const,
    () => schedule(),
  )
})

onBeforeUnmount(stopTip)
</script>

<template>
  <Transition name="page">
    <div v-if="showLoading" class="pet-loading" role="status">芙芙正在赶来…（首次加载约 16MB，之后会缓存）</div>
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
