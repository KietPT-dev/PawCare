import { api, fetchBinary, postJsonWithProgress } from '../../shared/api'

export const MAX_DISPUTE_FILES = 3
export const MAX_DISPUTE_FILE_BYTES = 2 * 1024 * 1024 // 2 MiB
export const MAX_DISPUTE_CONTENT_LENGTH = 5000
export const MAX_DISPUTE_FILENAME_LENGTH = 200
export const MAX_DISPUTE_CLIENT_ID_LENGTH = 80
export const MAX_DISPUTE_IMAGE_PIXELS = 25_000_000

export const ALLOWED_DISPUTE_MIME_TYPES = [
  'image/png',
  'image/jpeg',
  'application/pdf',
]

export function isTruthyFlag(value) {
  if (typeof value === 'boolean') return value
  if (typeof value === 'number') return value > 0
  if (typeof value === 'string') {
    const v = value.trim().toLowerCase()
    return v === 'true' || v === '1' || v === 'yes'
  }
  return false
}

export function formatByteSize(bytes) {
  const n = Number(bytes || 0)
  if (!Number.isFinite(n) || n <= 0) return '0 B'
  if (n < 1024) return `${n} B`
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`
  return `${(n / (1024 * 1024)).toFixed(2)} MiB`
}

export function disputeStatusMeta(status) {
  const code = String(status || '').trim().toUpperCase()
  switch (code) {
    case 'OPEN':
      return { code: 'OPEN', label: 'Đang mở · Chờ xem xét', badgeVariant: 'warning', isOpen: true }
    case 'IN_PROGRESS':
      return { code: 'IN_PROGRESS', label: 'Đang xử lý', badgeVariant: 'primary', isOpen: true }
    case 'RESOLVED':
      return { code: 'RESOLVED', label: 'Đã giải quyết (Chỉ đọc)', badgeVariant: 'success', isOpen: false }
    case 'REJECTED':
      return { code: 'REJECTED', label: 'Đã từ chối (Chỉ đọc)', badgeVariant: 'neutral', isOpen: false }
    default:
      return { code: code || 'UNKNOWN', label: code || 'Không xác định', badgeVariant: 'neutral', isOpen: false }
  }
}

/**
 * Enforces Provider-branch visibility invariants on dispute detail payloads:
 * - Never exposes Customer's initial complaint `content`.
 * - Keeps only messages and responseStates belonging to `audience = PROVIDER`.
 */
export function normalizeDisputeForProvider(raw) {
  if (!raw || typeof raw !== 'object') return null

  const status = String(raw.status || '').trim().toUpperCase()
  const isOpen = status === 'OPEN' || status === 'IN_PROGRESS'

  const rawMessages = Array.isArray(raw.messages) ? raw.messages : []
  const messages = rawMessages
    .filter(m => m && String(m.audience || '').trim().toUpperCase() === 'PROVIDER')
    .map(m => ({
      id: m.id,
      senderProfileId: m.senderProfileId ?? m.sender_profile_id ?? null,
      senderRole: String(m.senderRole ?? m.sender_role ?? '').trim().toUpperCase(),
      audience: 'PROVIDER',
      messageType: String(m.messageType ?? m.message_type ?? 'MESSAGE').trim().toUpperCase(),
      content: String(m.content ?? ''),
      createdAt: m.createdAt ?? m.created_at ?? null,
      attachments: (Array.isArray(m.attachments) ? m.attachments : []).map(att => ({
        id: att.id,
        filename: String(att.filename || 'tep-dinh-kem'),
        mediaType: String(att.mediaType ?? att.media_type ?? 'application/octet-stream'),
        byteSize: Number(att.byteSize ?? att.byte_size ?? 0),
      })),
    }))

  const rawStates = Array.isArray(raw.responseStates ?? raw.response_states)
    ? (raw.responseStates ?? raw.response_states)
    : []
  const providerStates = rawStates.filter(
    s => s && String(s.audience || '').trim().toUpperCase() === 'PROVIDER'
  )
  const awaitingProviderResponse = providerStates.some(s =>
    isTruthyFlag(s.awaitingResponse ?? s.awaiting_response)
  )

  return {
    id: raw.id,
    bookingId: raw.bookingId ?? raw.booking_id ?? null,
    status,
    isOpen,
    isClosed: !isOpen,
    createdAt: raw.createdAt ?? raw.created_at ?? null,
    messages,
    responseStates: providerStates.map(s => ({
      audience: 'PROVIDER',
      awaitingResponse: isTruthyFlag(s.awaitingResponse ?? s.awaiting_response),
    })),
    awaitingProviderResponse,
  }
}

export function newDisputeClientMessageId(complaintId) {
  const randomPart =
    globalThis.crypto?.randomUUID?.() ||
    `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`
  return `prv-${complaintId || 0}-${randomPart}`.slice(0, MAX_DISPUTE_CLIENT_ID_LENGTH)
}

export function sanitizeDisputeFilename(rawName) {
  if (typeof rawName !== 'string') return ''
  // Strip browser fakepath prefixes if present, then validate
  const base = rawName.trim()
  if (!base || base.includes('/') || base.includes('\\')) return ''
  for (let i = 0; i < base.length; i += 1) {
    const code = base.charCodeAt(i)
    if (code <= 0x1f || code === 0x7f) return ''
  }
  if (base.length > MAX_DISPUTE_FILENAME_LENGTH) return ''
  return base
}

/**
 * Matches backend `DisputeEvidenceService.detect(byte[])` magic-byte checks
 * for PNG, JPEG, and PDF.
 */
export function detectDisputeFileMime(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length === 0) return null

  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (
    bytes.length >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return 'image/png'
  }

  // JPEG: starts with FF D8 FF and ends with FF D9
  if (
    bytes.length >= 4 &&
    bytes[0] === 0xff &&
    bytes[1] === 0xd8 &&
    bytes[2] === 0xff &&
    bytes[bytes.length - 2] === 0xff &&
    bytes[bytes.length - 1] === 0xd9
  ) {
    return 'image/jpeg'
  }

  // PDF: starts with "%PDF-" and last 1024 bytes contain "%%EOF"
  if (
    bytes.length >= 10 &&
    bytes[0] === 0x25 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x44 &&
    bytes[3] === 0x46 &&
    bytes[4] === 0x2d
  ) {
    const tailStart = Math.max(0, bytes.length - 1024)
    let tail = ''
    for (let i = tailStart; i < bytes.length; i += 1) {
      tail += String.fromCharCode(bytes[i])
    }
    if (tail.includes('%%EOF')) return 'application/pdf'
  }

  return null
}

function readPngDimensions(bytes) {
  if (bytes.length < 24) return null
  // PNG IHDR starts at byte 12 ('IHDR'), width at 16..19, height at 20..23
  if (
    bytes[12] !== 0x49 ||
    bytes[13] !== 0x48 ||
    bytes[14] !== 0x44 ||
    bytes[15] === undefined ||
    bytes[15] !== 0x52
  ) {
    return null
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  const width = view.getUint32(16, false)
  const height = view.getUint32(20, false)
  return { width, height }
}

async function checkBrowserImagePixels(bytes, mimeType) {
  if (mimeType === 'image/png') {
    const dims = readPngDimensions(bytes)
    if (dims) {
      if (dims.width <= 0 || dims.height <= 0) {
        return 'Ảnh không hợp lệ.'
      }
      if (dims.width * dims.height > MAX_DISPUTE_IMAGE_PIXELS) {
        return 'Kích thước điểm ảnh vượt giới hạn 25 triệu pixel.'
      }
    }
  }

  if (typeof createImageBitmap === 'function' && typeof Blob !== 'undefined') {
    try {
      const bitmap = await createImageBitmap(new Blob([bytes], { type: mimeType }))
      const pixels = bitmap.width * bitmap.height
      bitmap.close?.()
      if (pixels <= 0) return 'Ảnh không hợp lệ.'
      if (pixels > MAX_DISPUTE_IMAGE_PIXELS) {
        return 'Kích thước điểm ảnh vượt giới hạn 25 triệu pixel.'
      }
    } catch (_) {
      return 'Ảnh bị hỏng hoặc không thể đọc được.'
    }
  }
  return ''
}

export function bytesToPureBase64(bytes) {
  if (!(bytes instanceof Uint8Array)) {
    throw new Error('Dữ liệu tệp không hợp lệ.')
  }
  if (typeof btoa !== 'function' && typeof Buffer !== 'undefined') {
    return Buffer.from(bytes).toString('base64')
  }
  let binary = ''
  const chunkSize = 0x8000
  for (let i = 0; i < bytes.length; i += chunkSize) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunkSize))
  }
  return btoa(binary)
}

async function readFileBytes(file) {
  if (file instanceof Uint8Array) return file
  if (typeof file?.arrayBuffer === 'function') {
    return new Uint8Array(await file.arrayBuffer())
  }
  if (typeof FileReader !== 'undefined') {
    return new Promise((resolve, reject) => {
      const reader = new FileReader()
      reader.onerror = () => reject(new Error('Không thể đọc tệp từ thiết bị.'))
      reader.onload = () => resolve(new Uint8Array(reader.result))
      reader.readAsArrayBuffer(file)
    })
  }
  throw new Error('Trình duyệt không hỗ trợ đọc tệp đính kèm.')
}

/**
 * Validates selected files against backend dispute contract and encodes valid files
 * into pure Base64 (without any data URL prefix).
 */
export async function prepareDisputeAttachments(selectedFiles, { existingCount = 0 } = {}) {
  const list = Array.from(selectedFiles || [])
  const errors = []
  const prepared = []

  if (existingCount + list.length > MAX_DISPUTE_FILES) {
    return {
      prepared: [],
      errors: [`Chỉ được đính kèm tối đa ${MAX_DISPUTE_FILES} tệp cho mỗi lần gửi giải trình.`],
    }
  }

  for (const file of list) {
    const rawName = String(file?.name || '').split(/[\\/]/).pop() || ''
    const filename = sanitizeDisputeFilename(rawName)
    if (!filename) {
      errors.push(`Tên tệp "${rawName || '(trống)'}" không hợp lệ (tối đa 200 ký tự, không chứa ký tự đặc biệt đường dẫn).`)
      continue
    }

    const size = Number(file?.size ?? file?.byteLength ?? 0)
    if (size <= 0) {
      errors.push(`Tệp "${filename}" đang rỗng (0 B).`)
      continue
    }
    if (size > MAX_DISPUTE_FILE_BYTES) {
      errors.push(`Tệp "${filename}" (${formatByteSize(size)}) vượt giới hạn 2 MiB mỗi tệp.`)
      continue
    }

    let bytes
    try {
      bytes = await readFileBytes(file)
    } catch (err) {
      errors.push(`Không thể đọc tệp "${filename}": ${err.message}`)
      continue
    }

    if (bytes.length === 0 || bytes.length > MAX_DISPUTE_FILE_BYTES) {
      errors.push(`Tệp "${filename}" vượt giới hạn 2 MiB.`)
      continue
    }

    const detectedMime = detectDisputeFileMime(bytes)
    if (!detectedMime || !ALLOWED_DISPUTE_MIME_TYPES.includes(detectedMime)) {
      errors.push(`Tệp "${filename}" không đúng định dạng cho phép. Chỉ chấp nhận PNG, JPEG hoặc PDF hợp lệ.`)
      continue
    }

    if (detectedMime.startsWith('image/')) {
      const pixelErr = await checkBrowserImagePixels(bytes, detectedMime)
      if (pixelErr) {
        errors.push(`Tệp "${filename}": ${pixelErr}`)
        continue
      }
    }

    const data = bytesToPureBase64(bytes)
    prepared.push({
      localId: `${filename}-${bytes.length}-${Date.now()}-${Math.random().toString(36).slice(2, 7)}`,
      filename,
      mediaType: detectedMime,
      byteSize: bytes.length,
      data,
    })
  }

  return { prepared, errors }
}

export function validateDisputeMessageDraft(content, attachments = []) {
  const trimmed = typeof content === 'string' ? content.trim() : ''
  if (!trimmed) {
    return 'Vui lòng nhập nội dung giải trình (từ 1 đến 5.000 ký tự).'
  }
  if (trimmed.length > MAX_DISPUTE_CONTENT_LENGTH) {
    return `Nội dung giải trình không được vượt quá ${MAX_DISPUTE_CONTENT_LENGTH.toLocaleString('vi-VN')} ký tự.`
  }
  if (attachments.length > MAX_DISPUTE_FILES) {
    return `Chỉ được đính kèm tối đa ${MAX_DISPUTE_FILES} tệp mỗi lần gửi.`
  }
  return ''
}

export async function fetchBookingDispute(bookingId, token, { apiCall = api } = {}) {
  const raw = await apiCall(`/bookings/${bookingId}/dispute`, { cache: 'no-store' }, token)
  return normalizeDisputeForProvider(raw)
}

export async function fetchDisputeDetail(complaintId, token, { apiCall = api } = {}) {
  const raw = await apiCall(`/disputes/${complaintId}`, { cache: 'no-store' }, token)
  return normalizeDisputeForProvider(raw)
}

export async function submitDisputeMessage(
  complaintId,
  { clientMessageId, content, attachments = [] },
  token,
  { onProgress, postCall = postJsonWithProgress } = {}
) {
  const payload = {
    clientMessageId,
    content: String(content || '').trim(),
    attachments: attachments.map(att => ({
      filename: att.filename,
      data: att.data,
    })),
  }
  return postCall(`/disputes/${complaintId}/messages`, payload, token, onProgress)
}

export async function fetchDisputeAttachmentFile(
  attachmentId,
  token,
  { binaryCall = fetchBinary } = {}
) {
  return binaryCall(`/disputes/attachments/${attachmentId}`, token)
}
