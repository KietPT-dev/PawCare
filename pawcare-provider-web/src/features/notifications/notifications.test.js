import { describe, expect, it, vi } from 'vitest'
import React from 'react'
import { renderToString } from 'react-dom/server'
import { ApiError } from '../../shared/api'
import Notifications from './Notifications'
import {
  classifyNotificationIntent,
  countUnreadNotifications,
  isBookingNotification,
  isDisputeNotification,
  isNotificationRead,
  normalizeNotificationList,
  parsePositiveId,
  resolveNotificationNavigation,
} from './notificationModel'
import { createNotificationStore } from './notificationStore'

describe('notificationModel - is_read normalization and ID parsing', () => {
  it('parses positive integer IDs strictly without guessing from free text', () => {
    expect(parsePositiveId(15)).toBe(15)
    expect(parsePositiveId('42')).toBe(42)
    expect(parsePositiveId(' 7 ')).toBe(7)
    expect(parsePositiveId(0)).toBeNull()
    expect(parsePositiveId(-3)).toBeNull()
    expect(parsePositiveId('0')).toBeNull()
    expect(parsePositiveId('#42')).toBeNull()
    expect(parsePositiveId('Booking #42')).toBeNull()
    expect(parsePositiveId(null)).toBeNull()
    expect(parsePositiveId(undefined)).toBeNull()
  })

  it('normalizes all server representations of is_read accurately', () => {
    expect(isNotificationRead({ is_read: false })).toBe(false)
    expect(isNotificationRead({ is_read: true })).toBe(true)
    expect(isNotificationRead({ is_read: 0 })).toBe(false)
    expect(isNotificationRead({ is_read: 1 })).toBe(true)
    expect(isNotificationRead({ is_read: '0' })).toBe(false)
    expect(isNotificationRead({ is_read: '1' })).toBe(true)
    expect(isNotificationRead({ is_read: 'false' })).toBe(false)
    expect(isNotificationRead({ is_read: 'true' })).toBe(true)
    expect(isNotificationRead({ is_read: [0] })).toBe(false)
    expect(isNotificationRead({ is_read: [1] })).toBe(true)
    expect(isNotificationRead({ is_read: { data: [0] } })).toBe(false)
    expect(isNotificationRead({ is_read: { data: [1] } })).toBe(true)
    expect(isNotificationRead({ isRead: true })).toBe(true)
    expect(isNotificationRead({ isRead: '0' })).toBe(false)
    expect(isNotificationRead({ read_at: '2026-12-03T10:00:00' })).toBe(true)
    expect(isNotificationRead({})).toBe(false)
  })

  it('normalizes lists and preserves in-flight optimistic reads', () => {
    const list = normalizeNotificationList(
      [
        { id: 1, is_read: 0 },
        { id: 2, is_read: '0' },
        { id: 3, is_read: 1 },
      ],
      { inFlightReadIds: new Set([2]) }
    )
    expect(list.map(x => x.is_read)).toEqual([false, true, true])
    expect(countUnreadNotifications(list)).toBe(1)
  })
})

describe('notificationModel - destination routing and fallback handling', () => {
  it('opens exact booking when reference_type=BOOKING and booking exists', async () => {
    const apiCall = vi.fn(async path => {
      if (path === '/bookings') return [{ id: 88, customer_name: 'Minh', status: 'PENDING_APPROVAL' }]
      return []
    })

    const outcome = await resolveNotificationNavigation(
      {
        id: 10,
        title: 'Booking chờ duyệt',
        notification_type: 'BOOKING_STATUS',
        reference_type: 'BOOKING',
        reference_id: 88,
      },
      { apiCall, token: 'tok' }
    )

    expect(outcome.destination).toBe('bookings')
    expect(outcome.bookingId).toBe(88)
    expect(outcome.booking.id).toBe(88)
  })

  it('never guesses booking ID from title or content when reference_id is missing', async () => {
    const apiCall = vi.fn()
    const item = {
      id: 11,
      title: 'Booking #88 chờ duyệt',
      content: 'Khách vừa thanh toán cho Booking #88.',
      notification_type: 'BOOKING_STATUS',
      reference_type: 'BOOKING',
      reference_id: null,
    }

    expect(classifyNotificationIntent(item).kind).toBe('fallback')

    const outcome = await resolveNotificationNavigation(item, { apiCall, token: 'tok' })
    expect(apiCall).not.toHaveBeenCalled()
    expect(outcome.destination).toBe('notifications')
    expect(outcome.reason).toBe('missing_reference')
    expect(outcome.explanation).toContain('thiếu mã tham chiếu')
  })

  it('falls back to notifications with explanation when referenced booking was deleted', async () => {
    const apiCall = vi.fn(async () => [{ id: 12 }])
    const outcome = await resolveNotificationNavigation(
      {
        id: 12,
        notification_type: 'BOOKING_COMPLETION',
        reference_type: 'BOOKING',
        reference_id: 999,
      },
      { apiCall, token: 'tok' }
    )

    expect(outcome.destination).toBe('notifications')
    expect(outcome.reason).toBe('target_deleted')
    expect(outcome.explanation).toContain('Booking #999')
  })

  it('opens matching conversation for CHAT_MESSAGE and handles deleted conversations', async () => {
    const apiFound = vi.fn(async path => {
      if (path.startsWith('/conversations?')) {
        return [{ id: 25, booking_id: 7, customer_name: 'Lan' }]
      }
      return []
    })

    const okOutcome = await resolveNotificationNavigation(
      {
        id: 20,
        notification_type: 'CHAT_MESSAGE',
        reference_type: 'CONVERSATION',
        reference_id: 25,
      },
      { apiCall: apiFound, token: 'tok' }
    )
    expect(okOutcome.destination).toBe('messages')
    expect(okOutcome.conversation.id).toBe(25)

    const apiDeleted = vi.fn(async path => {
      if (path.startsWith('/conversations?')) return []
      throw new ApiError('Conversation not found', 404)
    })

    const deletedOutcome = await resolveNotificationNavigation(
      {
        id: 21,
        notification_type: 'CHAT_MESSAGE',
        reference_type: 'CONVERSATION',
        reference_id: 404,
      },
      { apiCall: apiDeleted, token: 'tok' }
    )
    expect(deletedOutcome.destination).toBe('notifications')
    expect(deletedOutcome.reason).toBe('target_deleted')
  })

  it('routes wallet/withdrawal, reviews, provider approval, and keeps unsupported/unreferenced types on notifications', async () => {
    const apiCall = vi.fn(async path => {
      if (path === '/provider/wallet/withdrawals') return [{ id: 5, amount: 500000 }]
      if (path === '/provider/reviews') return [{ id: 9, rating: 5 }]
      if (path === '/provider/me') return { id: 3, status: 'APPROVED' }
      return []
    })

    const walletRes = await resolveNotificationNavigation(
      { id: 30, notification_type: 'WITHDRAWAL', reference_type: 'WITHDRAWAL', reference_id: 5 },
      { apiCall, token: 'tok' }
    )
    expect(walletRes.destination).toBe('wallet')

    const reviewRes = await resolveNotificationNavigation(
      { id: 31, notification_type: 'REVIEW', reference_type: 'REVIEW', reference_id: 9 },
      { apiCall, token: 'tok' }
    )
    expect(reviewRes.destination).toBe('reviews')

    const deletedReviewRes = await resolveNotificationNavigation(
      { id: 32, notification_type: 'REVIEW', reference_type: 'REVIEW', reference_id: 99 },
      { apiCall, token: 'tok' }
    )
    expect(deletedReviewRes.destination).toBe('notifications')
    expect(deletedReviewRes.reason).toBe('target_deleted')

    const approvalRes = await resolveNotificationNavigation(
      { id: 33, notification_type: 'PROVIDER_APPROVAL', reference_type: 'PROVIDER', reference_id: 3 },
      { apiCall, token: 'tok' }
    )
    expect(approvalRes.destination).toBe('provider_settings')

    // System notification whose title mentions wallet/booking must NOT guess destination
    const systemRes = await resolveNotificationNavigation(
      {
        id: 34,
        title: 'Thông báo hệ thống về ví và Booking #12',
        content: 'Bảo trì định kỳ.',
        notification_type: 'SYSTEM',
        reference_type: null,
        reference_id: null,
      },
      { apiCall, token: 'tok' }
    )
    expect(systemRes.destination).toBe('notifications')
    expect(systemRes.reason).toBe('missing_reference')

    const unsupportedRes = await resolveNotificationNavigation(
      {
        id: 35,
        title: 'Cảnh báo rủi ro',
        notification_type: 'AI_RISK',
        reference_type: 'AI_RISK_SCORE',
        reference_id: 4,
      },
      { apiCall, token: 'tok' }
    )
    expect(unsupportedRes.destination).toBe('notifications')
    expect(unsupportedRes.reason).toBe('unsupported_type')
  })

  it('routes DISPUTE / COMPLAINT and BOOKING_DISPUTE notifications directly to the booking dispute record and handles 403/404/missing ID', async () => {
    const apiCall = vi.fn(async path => {
      if (path === '/disputes/4') {
        return { id: 4, bookingId: 88, status: 'OPEN', messages: [], responseStates: [] }
      }
      if (path === '/disputes/403') throw new ApiError('Không có quyền xem hồ sơ này', 403)
      if (path === '/disputes/404') throw new ApiError('Không tìm thấy hồ sơ tranh chấp', 404)
      if (path === '/bookings') {
        return [{ id: 88, customer_name: 'Minh', status: 'DISPUTED', service_name: 'Spa' }]
      }
      return []
    })

    const complaintNotif = {
      id: 40,
      title: 'Cập nhật tranh chấp',
      content: 'Admin đã gửi cập nhật về hồ sơ tranh chấp.',
      notification_type: 'DISPUTE',
      reference_type: 'COMPLAINT',
      reference_id: 4,
    }
    expect(isDisputeNotification(complaintNotif)).toBe(true)

    const okDispute = await resolveNotificationNavigation(complaintNotif, { apiCall, token: 'tok' })
    expect(okDispute.destination).toBe('bookings')
    expect(okDispute.bookingId).toBe(88)
    expect(okDispute.openDispute).toBe(true)
    expect(okDispute.complaintId).toBe(4)

    const bookingDispute = await resolveNotificationNavigation(
      {
        id: 41,
        title: 'Booking đang có tranh chấp',
        notification_type: 'BOOKING_DISPUTE',
        reference_type: 'BOOKING',
        reference_id: 88,
      },
      { apiCall, token: 'tok' }
    )
    expect(bookingDispute.destination).toBe('bookings')
    expect(bookingDispute.bookingId).toBe(88)
    expect(bookingDispute.openDispute).toBe(true)

    const forbiddenDispute = await resolveNotificationNavigation(
      { id: 42, notification_type: 'DISPUTE', reference_type: 'COMPLAINT', reference_id: 403 },
      { apiCall, token: 'tok' }
    )
    expect(forbiddenDispute.destination).toBe('notifications')
    expect(forbiddenDispute.reason).toBe('forbidden')

    const deletedDispute = await resolveNotificationNavigation(
      { id: 43, notification_type: 'DISPUTE', reference_type: 'COMPLAINT', reference_id: 404 },
      { apiCall, token: 'tok' }
    )
    expect(deletedDispute.destination).toBe('notifications')
    expect(deletedDispute.reason).toBe('target_deleted')

    const missingRefDispute = await resolveNotificationNavigation(
      { id: 44, notification_type: 'DISPUTE', reference_type: 'COMPLAINT', reference_id: null },
      { apiCall, token: 'tok' }
    )
    expect(missingRefDispute.destination).toBe('notifications')
    expect(missingRefDispute.reason).toBe('missing_reference')
  })
})

describe('notificationStore - shared read synchronization, idempotency, rollback, and re-login', () => {
  it('optimistically updates unreadCount once, prevents double-decrement on repeat clicks, and opens already-read items without extra PUT', async () => {
    let serverRows = [
      { id: 1, title: 'Đơn mới', content: 'Chi tiết', notification_type: 'BOOKING_STATUS', reference_type: 'BOOKING', reference_id: 77, is_read: 0 },
      { id: 2, title: 'Rút tiền', content: 'Đã duyệt', notification_type: 'WITHDRAWAL', reference_type: 'WITHDRAWAL', reference_id: 3, is_read: 0 },
      { id: 3, title: 'Đánh giá', content: '5 sao', notification_type: 'REVIEW', reference_type: 'REVIEW', reference_id: 8, is_read: 1 },
    ]

    const putCalls = []
    const apiCall = vi.fn(async (path, options = {}) => {
      if (path === '/notifications') return serverRows.map(r => ({ ...r }))
      if (path === '/notifications/1/read' && options.method === 'PUT') {
        putCalls.push(path)
        serverRows = serverRows.map(r => (r.id === 1 ? { ...r, is_read: 1 } : r))
        return { success: true, id: 1, updated: 1, unreadCount: 1 }
      }
      if (path === '/bookings') return [{ id: 77, status: 'PENDING_APPROVAL' }]
      if (path === '/provider/reviews') return [{ id: 8, rating: 5 }]
      return []
    })

    const store = createNotificationStore({
      apiCall,
      getToken: () => 'provider-token',
      successDurationMs: 0,
    })

    await store.refreshNotifications()
    expect(store.getState().unreadCount).toBe(2)

    // Repeated rapid markRead calls on item #1 must decrement only once
    const p1 = store.markRead(store.getState().notifications[0])
    const p2 = store.markRead(store.getState().notifications[0])
    expect(store.getState().unreadCount).toBe(1)
    await Promise.all([p1, p2])
    expect(store.getState().unreadCount).toBe(1)
    expect(putCalls).toEqual(['/notifications/1/read'])

    // Clicking already-read item #3 opens reviews and never calls PUT or decrements unreadCount
    const navigated = []
    await store.openNotification(store.getState().notifications[2], {
      onNavigate: out => navigated.push(out.destination),
    })
    expect(navigated).toEqual(['reviews'])
    expect(store.getState().unreadCount).toBe(1)
    expect(putCalls).toHaveLength(1)

    // Simulate logout -> login again: server state remains authoritative (unreadCount stays 1)
    store.resetSession()
    expect(store.getState().notifications).toEqual([])
    expect(store.getState().unreadCount).toBe(0)

    await store.refreshNotifications()
    expect(store.getState().unreadCount).toBe(1)
    expect(isNotificationRead(store.getState().notifications[0])).toBe(true)
  })

  it('rolls back optimistic read, preserves error message, and re-syncs from server when PUT fails', async () => {
    const serverRows = [
      { id: 5, title: 'Tin nhắn', content: 'Xin chào', notification_type: 'CHAT_MESSAGE', reference_type: 'CONVERSATION', reference_id: 9, is_read: 0 },
    ]

    let getCount = 0
    const apiCall = vi.fn(async (path, options = {}) => {
      if (path === '/notifications') {
        getCount += 1
        return serverRows.map(r => ({ ...r }))
      }
      if (path === '/notifications/5/read' && options.method === 'PUT') {
        throw new ApiError('Máy chủ bận', 500)
      }
      return []
    })

    const store = createNotificationStore({
      apiCall,
      getToken: () => 'provider-token',
      successDurationMs: 0,
    })

    await store.refreshNotifications()
    expect(store.getState().unreadCount).toBe(1)

    const ok = await store.markRead(store.getState().notifications[0])
    expect(ok).toBe(false)
    // Allow background server reconciliation to settle
    await new Promise(resolve => setTimeout(resolve, 0))

    expect(store.getState().unreadCount).toBe(1)
    expect(isNotificationRead(store.getState().notifications[0])).toBe(false)
    expect(store.getState().actionError).toContain('Máy chủ bận')
    expect(getCount).toBeGreaterThanOrEqual(2)
  })
})

describe('Notifications page UI', () => {
  it('renders rows without per-row "Đã đọc" button, keeps "Đọc tất cả" / filters / "Làm mới", keyboard attributes, and fallback detail explanation', () => {
    const items = [
      {
        id: 101,
        title: 'Booking chờ duyệt',
        content: 'Booking #55 chờ bạn xác nhận.',
        notification_type: 'BOOKING_STATUS',
        reference_type: 'BOOKING',
        reference_id: 55,
        is_read: false,
        created_at: '2026-12-03T10:00:00Z',
      },
      {
        id: 102,
        title: 'Thông báo hệ thống',
        content: 'Đã cập nhật chính sách đối soát.',
        notification_type: 'SYSTEM',
        reference_type: null,
        reference_id: null,
        is_read: true,
        created_at: '2026-12-03T09:00:00Z',
      },
    ]

    expect(isBookingNotification(items[0])).toBe(true)
    expect(isBookingNotification(items[1])).toBe(false)

    const html = renderToString(
      React.createElement(Notifications, {
        token: 'mock',
        notifications: items,
        unreadCount: 1,
        loading: false,
        refreshing: false,
        selectedDetail: {
          notification: items[1],
          reason: 'missing_reference',
          explanation: 'Thông báo này không gắn tham chiếu đến màn hình chức năng cụ thể.',
        },
      })
    ).replace(/<!--\s*-->/g, '')

    expect(html).toContain('Trung tâm thông báo')
    expect(html).toContain('1 chưa đọc')
    expect(html).toContain('Đọc tất cả')
    expect(html).toContain('Làm mới')
    expect(html).toContain('Tất cả (2)')
    expect(html).toContain('Chưa đọc (1)')
    expect(html).toContain('Xem booking')
    expect(html).toContain('role="button"')
    expect(html).toContain('tabindex="0"')
    expect(html).toContain('notification-row-item unread')
    expect(html).toContain('notification-row-item read selected')
    expect(html).toContain('Thông báo này không gắn tham chiếu đến màn hình chức năng cụ thể.')
    // Per-row "Đã đọc" action button must be removed (only badge text in detail header may say Đã đọc)
    expect(html).not.toContain('title="Đánh dấu đã đọc"')
  })
})
