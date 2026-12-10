/** 图片压缩：上传前把过大的位图缩到长边 1920 并转 WebP，减少访客流量。 */
const MAX_EDGE = 1920
/** 小于该体积不做处理，避免无意义的重编码 */
const MIN_SIZE = 300 * 1024
const QUALITY = 0.85

const SKIP_TYPES = new Set(['image/gif', 'image/svg+xml'])

function loadImage(file: File): Promise<HTMLImageElement> {
  return new Promise((resolve, reject) => {
    const url = URL.createObjectURL(file)
    const image = new Image()
    image.onload = () => {
      URL.revokeObjectURL(url)
      resolve(image)
    }
    image.onerror = () => {
      URL.revokeObjectURL(url)
      reject(new Error('图片解码失败'))
    }
    image.src = url
  })
}

function canvasToFile(canvas: HTMLCanvasElement, name: string, type: string, quality: number): Promise<File | null> {
  return new Promise((resolve) => {
    canvas.toBlob(
      (blob) => {
        if (!blob) return resolve(null)
        const base = name.replace(/\.[^.]+$/, '') || 'image'
        resolve(new File([blob], `${base}.webp`, { type: blob.type }))
      },
      type,
      quality,
    )
  })
}

/**
 * 超过 300KB 的 jpg/png/webp 图片会被等比缩到长边 1920 并转 WebP(0.85)；
 * gif / svg / 小图 / 浏览器不支持时原样返回。
 */
export async function compressImage(file: File): Promise<File> {
  if (!file.type.startsWith('image/') || SKIP_TYPES.has(file.type) || file.size <= MIN_SIZE) return file

  try {
    const image = await loadImage(file)
    const scale = Math.min(1, MAX_EDGE / Math.max(image.naturalWidth, image.naturalHeight))
    // 尺寸本来就不大，压不出多少收益，直接原图
    if (scale === 1 && file.size <= 1024 * 1024) return file

    const width = Math.max(1, Math.round(image.naturalWidth * scale))
    const height = Math.max(1, Math.round(image.naturalHeight * scale))
    const canvas = document.createElement('canvas')
    canvas.width = width
    canvas.height = height
    const ctx = canvas.getContext('2d')
    if (!ctx) return file
    ctx.drawImage(image, 0, 0, width, height)

    const compressed = (await canvasToFile(canvas, file.name, 'image/webp', QUALITY)) ?? (await canvasToFile(canvas, file.name, 'image/jpeg', QUALITY))
    if (!compressed || compressed.size >= file.size) return file
    return compressed
  } catch {
    return file
  }
}
