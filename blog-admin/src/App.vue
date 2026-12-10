<script setup lang="ts">
import { RouterView } from 'vue-router'
import zhCn from 'element-plus/es/locale/lang/zh-cn'
</script>

<template>
  <!-- 按需引入后由 ConfigProvider 提供中文 locale（日期/分页等文案） -->
  <el-config-provider :locale="zhCn">
    <RouterView />
  </el-config-provider>
</template>
