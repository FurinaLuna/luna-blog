import { http } from './http'
import type { UploadResult } from './types'
import { compressImage } from '../utils/compress-image'

/**
 * 上传单个文件，返回可直接使用的 URL（相对路径）。
 * 图片会先在浏览器端压到长边 1920 / WebP，再上传，避免 5MB 原图直接给访客。
 */
export async function uploadFile(file: File, onProgress?: (percent: number) => void): Promise<UploadResult> {
  const prepared = await compressImage(file)
  const form = new FormData()
  form.append('file', prepared, prepared.name)

  return http.post<UploadResult>('/admin/upload', form, {
    timeout: 60000,
    headers: { 'Content-Type': 'multipart/form-data' },
    onUploadProgress(event) {
      if (!onProgress || !event.total) return
      onProgress(Math.round((event.loaded / event.total) * 100))
    },
  })
}
