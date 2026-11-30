<script setup lang="ts">
import { onMounted, watch } from 'vue'
import { useSiteStore } from '@/stores/site'

/**
 * Live2D 桌宠：只在后台开启且配置了模型地址后才加载。
 * - 懒加载：首屏空闲后才 import oh-my-live2d（含 Cubism Core，体积较大），避免拖慢首屏
 * - 模型文件（.moc3 与贴图，约 16MB）不放仓库，由后台配置的地址从服务器拉取并浏览器缓存
 */
const site = useSiteStore()

let staged = false
let idleHandle: number | null = null

function isMobileViewport(): boolean {
  return window.matchMedia('(max-width: 767px)').matches
}

function canStage(): boolean {
  const url = (site.config?.petModelUrl ?? '').trim()
  if (!site.config?.petEnabled || !url) return false
  if (!site.config.petMobile && isMobileViewport()) return false
  return !staged
}

async function stage(): Promise<void> {
  if (!canStage()) return
  staged = true
  const url = (site.config?.petModelUrl ?? '').trim()
  const scale = typeof site.config?.petScale === 'number' ? site.config.petScale : 0.2
  try {
    const { loadOml2d } = await import('oh-my-live2d')
    loadOml2d({
      models: [{ path: url, scale, position: [0, 40], volume: 0 }],
      mobileDisplay: Boolean(site.config?.petMobile),
      dockedPosition: 'right',
      menus: { disable: true },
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
  } catch (error) {
    staged = false
    console.warn('[luna-pet] 桌宠加载失败', error)
  }
}

function schedule(): void {
  if (idleHandle !== null) return
  idleHandle = window.setTimeout(() => {
    idleHandle = null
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
</script>

<template>
  <!-- 舞台由 oh-my-live2d 挂到 body，这里只做逻辑 -->
  <span class="hidden" aria-hidden="true" />
</template>
