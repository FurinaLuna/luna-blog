import { fileURLToPath, URL } from 'node:url'
import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'
import tailwindcss from '@tailwindcss/vite'
import Components from 'unplugin-vue-components/vite'
import { ElementPlusResolver } from 'unplugin-vue-components/resolvers'

export default defineConfig({
  plugins: [
    vue(),
    tailwindcss(),
    // Element Plus 按需注册：模板里的 <el-*> 与 v-loading 指令在构建时自动引入，不再整包注册
    Components({
      resolvers: [ElementPlusResolver({ importStyle: false })],
      // 不生成 components.d.ts：Element Plus 的 Table 会把 row 推断成 Record<PropertyKey, any>，与各页面分页类型冲突（TS2345）
      dts: false,
    }),
  ],
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  server: {
    port: 5174,
    proxy: {
      '/api': { target: 'http://127.0.0.1:3000', changeOrigin: true },
      '/uploads': { target: 'http://127.0.0.1:3000', changeOrigin: true },
    },
  },
  preview: {
    port: 5174,
  },
  build: {
    target: 'es2022',
    chunkSizeWarningLimit: 2000,
  },
})
