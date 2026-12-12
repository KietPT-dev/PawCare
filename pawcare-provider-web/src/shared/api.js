// VITE_API_URL is supplied by each environment.  The fallback only targets the
// local Vite proxy/API path and never embeds a deployed host in the bundle.
export const API_BASE = import.meta.env.VITE_API_URL || '/api/v1'

export class ApiError extends Error {
  constructor(message, status = 0, code = null, details = null) {
    super(message)
    this.status = status
    this.code = code
    this.details = details
  }
}

export async function api(path, options = {}, token) {
  let response
  try {
    response = await fetch(`${API_BASE}${path}`, {
      ...options,
      headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(options.headers || {}) }
    })
  } catch (_) {
    throw new ApiError('Không thể kết nối đến máy chủ. Vui lòng thử lại.')
  }
  const body = await response.json().catch(() => ({}))
  if (response.status === 401) window.dispatchEvent(new Event('pawcare:unauthorized'))
  if (!response.ok) {
    throw new ApiError(
      body.error || body.message || `Lỗi ${response.status}`,
      response.status,
      body.code || null,
      body
    )
  }
  return body
}

export const rowsOf = value => Array.isArray(value) ? value : (value?.data || [])

// Covers are stored by the API as public paths (for example
// /api/v1/media/provider-covers/cover.webp). Resolve them through the API
// origin rather than allowing a web page host to leak into the image URL.
export function resolveMediaUrl(value, version, apiBase = API_BASE, pageOrigin = globalThis.location?.origin) {
  const raw = typeof value === 'string' ? value.trim() : ''
  if (!raw) return null
  try {
    const absolute = /^https?:\/\//i.test(raw)
    const base = new URL(apiBase, pageOrigin || 'http://pawcare.local')
    const url = absolute ? new URL(raw) : raw.startsWith('/')
      ? new URL(raw, base.origin)
      : new URL(raw.replace(/^\/+/, ''), `${base.origin}/`)
    if (version) url.searchParams.set('v', String(version))
    return url.toString()
  } catch (_) {
    return null
  }
}

// XMLHttpRequest exposes upload progress; FormData lets the browser set the
// multipart boundary (setting Content-Type here would break the request).
export function uploadFile(path, file, token, onProgress) {
  return new Promise((resolve, reject) => {
    const request = new XMLHttpRequest()
    request.open('POST', `${API_BASE}${path}`)
    if (token) request.setRequestHeader('Authorization', `Bearer ${token}`)
    request.upload.onprogress = event => { if (event.lengthComputable) onProgress?.(Math.round(event.loaded / event.total * 100)) }
    request.onerror = () => reject(new ApiError('Không thể tải ảnh lên. Vui lòng thử lại.'))
    request.onload = () => {
      const body = (() => { try { return JSON.parse(request.responseText || '{}') } catch { return {} } })()
      if (request.status === 401) globalThis.window?.dispatchEvent?.(new Event('pawcare:unauthorized'))
      if (request.status < 200 || request.status >= 300) reject(new ApiError(body.error || `Lỗi ${request.status}`, request.status))
      else resolve(body)
    }
    const form = new FormData(); form.append('file', file); request.send(form)
  })
}

/**
 * Sends a JSON POST body while reporting real upload progress via XMLHttpRequest.
 * Falls back to `api()` in non-browser/SSR test environments without XMLHttpRequest.
 */
export function postJsonWithProgress(path, payload, token, onProgress) {
  const serialized = JSON.stringify(payload)
  if (typeof XMLHttpRequest === 'undefined') {
    onProgress?.(100)
    return api(path, { method: 'POST', body: serialized }, token)
  }

  return new Promise((resolve, reject) => {
    const request = new XMLHttpRequest()
    request.open('POST', `${API_BASE}${path}`)
    request.setRequestHeader('Content-Type', 'application/json')
    if (token) request.setRequestHeader('Authorization', `Bearer ${token}`)
    request.upload.onprogress = event => {
      if (event.lengthComputable && event.total > 0) {
        onProgress?.(Math.min(100, Math.round((event.loaded / event.total) * 100)))
      }
    }
    request.onerror = () =>
      reject(new ApiError('Không thể kết nối đến máy chủ khi gửi dữ liệu. Vui lòng thử lại.'))
    request.onload = () => {
      const body = (() => {
        try { return JSON.parse(request.responseText || '{}') } catch { return {} }
      })()
      if (request.status === 401) {
        globalThis.window?.dispatchEvent?.(new Event('pawcare:unauthorized'))
      }
      if (request.status < 200 || request.status >= 300) {
        reject(new ApiError(body.error || `Lỗi ${request.status}`, request.status))
      } else {
        onProgress?.(100)
        resolve(body)
      }
    }
    request.send(serialized)
  })
}

function parseContentDispositionFilename(header) {
  if (!header || typeof header !== 'string') return ''
  const utf8Match = header.match(/filename\*=UTF-8''([^;\r\n]+)/i)
  if (utf8Match?.[1]) {
    try { return decodeURIComponent(utf8Match[1].trim().replace(/^"|"$/g, '')) } catch (_) {}
  }
  const plainMatch = header.match(/filename="?([^";\r\n]+)"?/i)
  return plainMatch?.[1]?.trim() || ''
}

/**
 * Fetches an authenticated private binary resource (such as dispute evidence)
 * without caching or exposing bearer tokens in URLs.
 */
export async function fetchBinary(path, token) {
  let response
  try {
    response = await fetch(`${API_BASE}${path}`, {
      method: 'GET',
      cache: 'no-store',
      headers: token ? { Authorization: `Bearer ${token}` } : {},
    })
  } catch (_) {
    throw new ApiError('Không thể kết nối đến máy chủ để tải tệp. Vui lòng thử lại.')
  }

  if (response.status === 401) {
    globalThis.window?.dispatchEvent?.(new Event('pawcare:unauthorized'))
  }

  if (!response.ok) {
    const body = await response.json().catch(() => ({}))
    throw new ApiError(body.error || `Lỗi ${response.status}`, response.status)
  }

  const blob = await response.blob()
  const contentType = response.headers.get('content-type') || blob.type || 'application/octet-stream'
  const filename = parseContentDispositionFilename(response.headers.get('content-disposition'))
  return { blob, contentType, filename }
}
