import { describe, expect, it, vi } from 'vitest'
import React from 'react'
import { renderToString } from 'react-dom/server'
import { ApiError } from '../../shared/api'
import DisputeCorrespondenceModal from './DisputeCorrespondenceModal'
import {
  MAX_DISPUTE_FILE_BYTES,
  detectDisputeFileMime,
  fetchDisputeAttachmentFile,
  newDisputeClientMessageId,
  normalizeDisputeForProvider,
  prepareDisputeAttachments,
  submitDisputeMessage,
  validateDisputeMessageDraft,
} from './disputeModel'

function makePngBytes(width = 2, height = 2) {
  const bytes = new Uint8Array(32)
  // PNG signature
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 0)
  // IHDR chunk length (13) + 'IHDR'
  bytes.set([0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52], 8)
  const view = new DataView(bytes.buffer)
  view.setUint32(16, width, false)
  view.setUint32(20, height, false)
  return bytes
}

function makeJpegBytes() {
  return new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0xff, 0xd9])
}

function makePdfBytes() {
  const text = '%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n'
  return new Uint8Array(Array.from(text).map(ch => ch.charCodeAt(0)))
}

function mockFile(name, bytes) {
  return {
    name,
    size: bytes.byteLength,
    arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
  }
}

describe('disputeModel - Provider privacy & visibility rules', () => {
  it('never exposes Customer initial complaint or Customer-audience messages/states to Provider', () => {
    const rawPayload = {
      id: 9,
      bookingId: 42,
      status: 'OPEN',
      createdAt: '2026-12-04T08:00:00',
      // Even if a malformed response included customer initial content or CUSTOMER messages,
      // Provider normalization must exclude them completely.
      content: 'Nội dung khiếu nại riêng của Customer không được lộ',
      messages: [
        {
          id: 1,
          senderRole: 'CUSTOMER',
          audience: 'CUSTOMER',
          messageType: 'MESSAGE',
          content: 'Tin nhắn riêng của Customer với Admin',
          attachments: [{ id: 500, filename: 'customer-secret.png', mediaType: 'image/png', byteSize: 1200 }],
        },
        {
          id: 2,
          senderRole: 'ADMIN',
          audience: 'CUSTOMER',
          messageType: 'REQUEST',
          content: 'Yêu cầu Admin gửi riêng cho Customer',
          attachments: [],
        },
        {
          id: 3,
          senderRole: 'ADMIN',
          audience: 'PROVIDER',
          messageType: 'REQUEST',
          content: 'Đề nghị cơ sở cung cấp ảnh trước và sau dịch vụ.',
          createdAt: '2026-12-04T09:00:00',
          attachments: [],
        },
        {
          id: 4,
          senderRole: 'PROVIDER',
          audience: 'PROVIDER',
          messageType: 'MESSAGE',
          content: 'Cơ sở xin gửi biên bản check-in và hình ảnh.',
          createdAt: '2026-12-04T09:15:00',
          attachments: [{ id: 601, filename: 'checkin.pdf', mediaType: 'application/pdf', byteSize: 4096 }],
        },
      ],
      responseStates: [
        { audience: 'CUSTOMER', awaitingResponse: 0 },
        { audience: 'PROVIDER', awaitingResponse: 1 },
      ],
    }

    const normalized = normalizeDisputeForProvider(rawPayload)
    expect('content' in normalized).toBe(false)
    expect(normalized.awaitingProviderResponse).toBe(true)
    expect(normalized.messages).toHaveLength(2)
    expect(normalized.messages.map(m => m.id)).toEqual([3, 4])
    expect(normalized.messages.every(m => m.audience === 'PROVIDER')).toBe(true)
    expect(JSON.stringify(normalized)).not.toContain('customer-secret.png')
    expect(JSON.stringify(normalized)).not.toContain('Nội dung khiếu nại riêng của Customer')
  })

  it('rejects cross-party attachment access with 403 Forbidden via authenticated binary fetcher', async () => {
    const binaryCall = vi.fn(async path => {
      if (path === '/disputes/attachments/500') {
        throw new ApiError('Không có quyền xem tệp', 403)
      }
      return { blob: new Blob(['ok']), contentType: 'application/pdf', filename: 'checkin.pdf' }
    })

    await expect(
      fetchDisputeAttachmentFile(500, 'provider-jwt', { binaryCall })
    ).rejects.toMatchObject({
      status: 403,
      message: 'Không có quyền xem tệp',
    })

    const ownFile = await fetchDisputeAttachmentFile(601, 'provider-jwt', { binaryCall })
    expect(ownFile.filename).toBe('checkin.pdf')
  })
})

describe('disputeModel - file constraints, magic-byte validation, and pure Base64', () => {
  it('detects valid PNG, JPEG, PDF and encodes pure Base64 without data URL prefix', async () => {
    expect(detectDisputeFileMime(makePngBytes())).toBe('image/png')
    expect(detectDisputeFileMime(makeJpegBytes())).toBe('image/jpeg')
    expect(detectDisputeFileMime(makePdfBytes())).toBe('application/pdf')

    const { prepared, errors } = await prepareDisputeAttachments([
      mockFile('anh-truoc.png', makePngBytes()),
      mockFile('anh-sau.jpg', makeJpegBytes()),
      mockFile('bien-ban.pdf', makePdfBytes()),
    ])

    expect(errors).toEqual([])
    expect(prepared).toHaveLength(3)
    expect(prepared[0].data.startsWith('data:')).toBe(false)
    expect(prepared[0].mediaType).toBe('image/png')
    expect(prepared[1].mediaType).toBe('image/jpeg')
    expect(prepared[2].mediaType).toBe('application/pdf')
  })

  it('enforces max 3 files, max 2 MiB per file, valid magic bytes, and <= 25 MP image dimensions', async () => {
    // > 3 files rejected
    const tooMany = await prepareDisputeAttachments([
      mockFile('1.png', makePngBytes()),
      mockFile('2.png', makePngBytes()),
      mockFile('3.png', makePngBytes()),
      mockFile('4.png', makePngBytes()),
    ])
    expect(tooMany.prepared).toEqual([])
    expect(tooMany.errors[0]).toContain('tối đa 3 tệp')

    // > 2 MiB rejected
    const oversizedBytes = new Uint8Array(MAX_DISPUTE_FILE_BYTES + 10)
    const oversized = await prepareDisputeAttachments([mockFile('big.pdf', oversizedBytes)])
    expect(oversized.prepared).toEqual([])
    expect(oversized.errors[0]).toContain('2 MiB')

    // Disguised non-PDF file rejected
    const fakePdf = new Uint8Array(Array.from('not really a pdf').map(c => c.charCodeAt(0)))
    const invalidFormat = await prepareDisputeAttachments([mockFile('fake.pdf', fakePdf)])
    expect(invalidFormat.prepared).toEqual([])
    expect(invalidFormat.errors[0]).toContain('PNG, JPEG hoặc PDF')

    // > 25 MP PNG rejected
    const hugePixelPng = makePngBytes(6000, 5000) // 30,000,000 > 25,000,000
    const hugePixels = await prepareDisputeAttachments([mockFile('huge.png', hugePixelPng)])
    expect(hugePixels.prepared).toEqual([])
    expect(hugePixels.errors[0]).toContain('25 triệu pixel')
  })
})

describe('disputeModel - idempotent submission and draft validation', () => {
  it('validates content length 1..5000 and preserves clientMessageId on retry', async () => {
    expect(validateDisputeMessageDraft('   ')).toContain('1 đến 5.000')
    expect(validateDisputeMessageDraft('a'.repeat(5001))).toContain('5.000')
    expect(validateDisputeMessageDraft('Giải trình hợp lệ')).toBe('')

    const clientMessageId = newDisputeClientMessageId(12)
    expect(clientMessageId.length).toBeLessThanOrEqual(80)

    const sentPayloads = []
    let attempt = 0
    const postCall = vi.fn(async (path, payload, _token, onProgress) => {
      attempt += 1
      onProgress?.(60)
      sentPayloads.push({ path, payload })
      if (attempt === 1) throw new ApiError('Mất kết nối mạng tạm thời', 0)
      onProgress?.(100)
      return { ids: [101], idempotent: true }
    })

    const draft = {
      clientMessageId,
      content: '  Đã hoàn tất dịch vụ đúng quy trình. ',
      attachments: [{ filename: 'proof.pdf', data: 'JVBERi0xLjQ=' }],
    }

    await expect(
      submitDisputeMessage(12, draft, 'tok', { postCall })
    ).rejects.toThrow('Mất kết nối')

    const retryResult = await submitDisputeMessage(12, draft, 'tok', { postCall })
    expect(retryResult).toEqual({ ids: [101], idempotent: true })
    expect(sentPayloads).toHaveLength(2)
    expect(sentPayloads[0].payload.clientMessageId).toBe(clientMessageId)
    expect(sentPayloads[1].payload.clientMessageId).toBe(clientMessageId)
    expect(sentPayloads[1].payload.content).toBe('Đã hoàn tất dịch vụ đúng quy trình.')
  })
})

describe('DisputeCorrespondenceModal SSR rendering', () => {
  it('renders open dispute with Admin request banner, Provider-only thread, file limits, and composer', () => {
    const html = renderToString(
      React.createElement(DisputeCorrespondenceModal, {
        isOpen: true,
        token: 'mock',
        booking: { id: 42, service_name: 'Tắm sấy' },
        initialDispute: {
          id: 7,
          bookingId: 42,
          status: 'OPEN',
          createdAt: '2026-12-04T08:30:00Z',
          content: 'Bí mật riêng của Customer',
          messages: [
            {
              id: 1,
              senderRole: 'CUSTOMER',
              audience: 'CUSTOMER',
              messageType: 'MESSAGE',
              content: 'Tin nhắn phía Customer',
              attachments: [],
            },
            {
              id: 2,
              senderRole: 'ADMIN',
              audience: 'PROVIDER',
              messageType: 'REQUEST',
              content: 'Vui lòng gửi ảnh khu vực chăm sóc và phiếu xác nhận.',
              createdAt: '2026-12-04T09:00:00Z',
              attachments: [],
            },
          ],
          responseStates: [{ audience: 'PROVIDER', awaitingResponse: true }],
        },
      })
    ).replace(/<!--\s*-->/g, '')

    expect(html).toContain('Hồ sơ tranh chấp #7 · Booking #42')
    expect(html).toContain('Admin chờ bạn phản hồi')
    expect(html).toContain('Yêu cầu bổ sung bằng chứng')
    expect(html).toContain('Vui lòng gửi ảnh khu vực chăm sóc và phiếu xác nhận.')
    expect(html).toContain('tối đa 3 tệp/lần gửi · tối đa 2 MiB/tệp · định dạng PNG, JPEG hoặc PDF')
    expect(html).toContain('Gửi giải trình cho Admin')
    expect(html).not.toContain('Bí mật riêng của Customer')
    expect(html).not.toContain('Tin nhắn phía Customer')
  })

  it('renders closed RESOLVED dispute in read-only mode without submission form', () => {
    const html = renderToString(
      React.createElement(DisputeCorrespondenceModal, {
        isOpen: true,
        token: 'mock',
        booking: { id: 42 },
        initialDispute: {
          id: 7,
          bookingId: 42,
          status: 'RESOLVED',
          createdAt: '2026-12-04T08:30:00Z',
          messages: [],
          responseStates: [],
        },
      })
    ).replace(/<!--\s*-->/g, '')

    expect(html).toContain('Đã giải quyết (Chỉ đọc)')
    expect(html).toContain('Hồ sơ tranh chấp đã đóng (Chỉ đọc)')
    expect(html).not.toContain('Gửi giải trình cho Admin')
  })
})
