import { api, rowsOf } from '../../shared/api'

/**
 * Parses a positive integer identifier strictly from structured ID values.
 * Never extracts numbers from free-form text such as titles or descriptions.
 */
export function parsePositiveId(value) {
  if (typeof value === 'number') {
    return Number.isInteger(value) && value > 0 ? value : null
  }
  if (typeof value === 'string') {
    const trimmed = value.trim()
    if (!/^[1-9]\d*$/.test(trimmed)) return null
    const parsed = Number(trimmed)
    return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : null
  }
  return null
}

export function getNotificationId(item) {
  if (!item || typeof item !== 'object') return null
  return parsePositiveId(item.id ?? item.notification_id ?? item.notificationId)
}

/**
 * Normalizes `is_read` across MySQL TINYINT(1) / JDBC / JSON representations:
 * boolean (`true`/`false`), numeric (`1`/`0`), string (`'1'`/`'0'`/`'true'`/`'false'`),
 * byte-array shapes (`[1]`/`[0]`), camelCase `isRead`, and `read_at` fallback.
 */
export function isNotificationRead(item) {
  if (!item || typeof item !== 'object') return false

  const raw = item.is_read !== undefined && item.is_read !== null
    ? item.is_read
    : item.isRead

  if (typeof raw === 'boolean') return raw
  if (typeof raw === 'number') return raw > 0
  if (typeof raw === 'string') {
    const normalized = raw.trim().toLowerCase()
    if (normalized === '1' || normalized === 'true' || normalized === 'yes') return true
    if (normalized === '0' || normalized === 'false' || normalized === 'no' || normalized === '') return false
  }
  if (Array.isArray(raw) && raw.length > 0) {
    return Number(raw[0]) > 0
  }
  if (raw && typeof raw === 'object' && Array.isArray(raw.data) && raw.data.length > 0) {
    return Number(raw.data[0]) > 0
  }

  return Boolean(item.read_at || item.readAt)
}

export function normalizeNotification(item, { forceRead = false } = {}) {
  if (!item || typeof item !== 'object') return item
  const read = forceRead || isNotificationRead(item)
  return {
    ...item,
    is_read: read,
  }
}

export function normalizeNotificationList(rawResponse, { inFlightReadIds = new Set(), markingAll = false } = {}) {
  const list = rowsOf(rawResponse)
  if (!Array.isArray(list)) return []
  return list.map(item => {
    const id = getNotificationId(item)
    const forceRead = Boolean(markingAll || (id !== null && inFlightReadIds.has(id)))
    return normalizeNotification(item, { forceRead })
  })
}

export function countUnreadNotifications(list) {
  if (!Array.isArray(list)) return 0
  return list.reduce((count, item) => count + (isNotificationRead(item) ? 0 : 1), 0)
}

function normalizedCode(value) {
  return typeof value === 'string' || typeof value === 'number'
    ? String(value).trim().toUpperCase()
    : ''
}

export function isDisputeNotification(item) {
  if (!item || typeof item !== 'object') return false
  const refType = normalizedCode(item.reference_type ?? item.referenceType)
  const notifType = normalizedCode(item.notification_type ?? item.notificationType)
  if (refType === 'COMPLAINT' || refType === 'DISPUTE') return true
  if (notifType === 'DISPUTE' || notifType === 'COMPLAINT' || notifType === 'BOOKING_DISPUTE') {
    return true
  }
  return false
}

export function isBookingNotification(item) {
  if (!item || typeof item !== 'object') return false
  const refType = normalizedCode(item.reference_type ?? item.referenceType)
  const notifType = normalizedCode(item.notification_type ?? item.notificationType)
  if (refType === 'BOOKING') return true
  if (!refType && notifType.startsWith('BOOKING')) return true
  return false
}

/**
 * Classifies notification navigation strictly from structured fields
 * (`reference_type`, `reference_id`, `notification_type`).
 * Never guesses IDs or destinations from `title` or `content`.
 */
export function classifyNotificationIntent(item) {
  if (!item || typeof item !== 'object') {
    return {
      kind: 'fallback',
      reason: 'missing_reference',
      explanation: 'Thông báo không hợp lệ hoặc thiếu dữ liệu tham chiếu.',
    }
  }

  const refType = normalizedCode(item.reference_type ?? item.referenceType)
  const notifType = normalizedCode(item.notification_type ?? item.notificationType)
  const refId = parsePositiveId(item.reference_id ?? item.referenceId)

  // 1. Booking notifications (including BOOKING_DISPUTE with reference_type=BOOKING)
  if (refType === 'BOOKING' || (!refType && notifType.startsWith('BOOKING'))) {
    if (refId === null) {
      return {
        kind: 'fallback',
        reason: 'missing_reference',
        explanation: 'Thông báo lịch hẹn này thiếu mã tham chiếu booking nên không thể mở chi tiết đơn đặt lịch.',
      }
    }
    return {
      kind: 'booking',
      refId,
      openDispute: notifType === 'BOOKING_DISPUTE',
    }
  }

  // 2. Dispute / Complaint notifications (reference_type=COMPLAINT|DISPUTE)
  if (
    refType === 'COMPLAINT' ||
    refType === 'DISPUTE' ||
    (!refType && (notifType === 'DISPUTE' || notifType === 'COMPLAINT'))
  ) {
    if (refId === null) {
      return {
        kind: 'fallback',
        reason: 'missing_reference',
        explanation: 'Thông báo tranh chấp này thiếu mã hồ sơ tham chiếu nên không thể mở chi tiết hồ sơ tranh chấp.',
      }
    }
    return { kind: 'dispute', refId }
  }

  // 3. Chat / Conversation notifications -> must have a valid conversation ID
  if (
    refType === 'CONVERSATION' ||
    (!refType && (notifType === 'CHAT_MESSAGE' || notifType === 'CHAT' || notifType === 'MESSAGE'))
  ) {
    if (refId === null) {
      return {
        kind: 'fallback',
        reason: 'missing_reference',
        explanation: 'Thông báo tin nhắn này thiếu mã tham chiếu hội thoại nên không thể mở cuộc trò chuyện.',
      }
    }
    return { kind: 'conversation', refId }
  }

  // 4. Wallet, Withdrawal, Payout
  if (refType === 'WITHDRAWAL' || refType === 'WITHDRAWAL_REQUEST' || (!refType && notifType === 'WITHDRAWAL')) {
    return { kind: 'wallet', subKind: 'withdrawal', refId }
  }
  if (refType === 'PAYOUT' || (!refType && notifType === 'PAYOUT')) {
    return { kind: 'wallet', subKind: 'payout', refId }
  }
  if (refType === 'WALLET' || refType === 'ESCROW' || (!refType && notifType === 'WALLET')) {
    return { kind: 'wallet', subKind: 'wallet', refId }
  }

  // 5. Reviews
  if (refType === 'REVIEW' || (!refType && notifType === 'REVIEW')) {
    return { kind: 'reviews', refId }
  }

  // 6. Operations & Reports & Provider Profile
  if (refType === 'SERVICE' || (!refType && notifType === 'SERVICE')) {
    return { kind: 'operations', page: 'services', label: 'Dịch vụ', endpoint: '/provider/services', refId }
  }
  if (refType === 'STAFF' || (!refType && notifType === 'STAFF')) {
    return { kind: 'operations', page: 'staff', label: 'Nhân viên', endpoint: '/provider/staff', refId }
  }
  if (refType === 'SCHEDULE' || refType === 'STAFF_SCHEDULE' || (!refType && notifType === 'SCHEDULE')) {
    return { kind: 'operations', page: 'schedules', label: 'Lịch làm việc', endpoint: '/provider/schedules', refId }
  }
  if (refType === 'REPORT' || (!refType && notifType === 'REPORT')) {
    return { kind: 'reports', refId }
  }
  if (refType === 'PROVIDER' || notifType === 'PROVIDER_APPROVAL') {
    return { kind: 'provider_profile', refId }
  }

  // 7. Missing reference vs Unsupported type
  const genericTypes = new Set(['', 'SYSTEM', 'GENERAL', 'INFO', 'ANNOUNCEMENT', 'NOTIFICATION'])
  if (!refType && genericTypes.has(notifType)) {
    return {
      kind: 'fallback',
      reason: 'missing_reference',
      explanation: 'Thông báo này không gắn tham chiếu đến màn hình chức năng cụ thể. Bạn có thể xem đầy đủ nội dung tại đây.',
    }
  }

  return {
    kind: 'fallback',
    reason: 'unsupported_type',
    explanation: 'Loại thông báo này chưa hỗ trợ mở trang chức năng riêng trên Provider Portal. Nội dung chi tiết được hiển thị tại đây.',
  }
}

/**
 * Resolves the concrete Portal destination and verifies referenced entities against
 * backend APIs so deleted or inaccessible targets stay on Notifications with a clear message.
 */
export async function resolveNotificationNavigation(
  item,
  { apiCall = api, token, cachedBookings = [] } = {}
) {
  const intent = classifyNotificationIntent(item)

  if (intent.kind === 'fallback') {
    return {
      destination: 'notifications',
      notification: item,
      reason: intent.reason,
      explanation: intent.explanation,
    }
  }

  if (intent.kind === 'booking') {
    try {
      const bookingsList = rowsOf(await apiCall('/bookings', { cache: 'no-store' }, token))
      const matched = bookingsList.find(b => parsePositiveId(b.id) === intent.refId)
      if (!matched) {
        return {
          destination: 'notifications',
          notification: item,
          bookingsList,
          reason: 'target_deleted',
          explanation: `Booking #${intent.refId} không còn tồn tại hoặc đã bị xóa nên không thể mở chi tiết lịch hẹn.`,
        }
      }
      return {
        destination: 'bookings',
        bookingId: intent.refId,
        booking: matched,
        openDispute: Boolean(intent.openDispute),
        bookingsList,
      }
    } catch (error) {
      const cached = Array.isArray(cachedBookings)
        ? cachedBookings.find(b => parsePositiveId(b.id) === intent.refId)
        : null
      if (cached) {
        return {
          destination: 'bookings',
          bookingId: intent.refId,
          booking: cached,
          openDispute: Boolean(intent.openDispute),
        }
      }
      return {
        destination: 'notifications',
        notification: item,
        reason: 'verification_failed',
        explanation: `Không thể tải Booking #${intent.refId} (${error.message || 'Lỗi kết nối'}). Bạn có thể xem nội dung thông báo tại đây.`,
      }
    }
  }

  if (intent.kind === 'dispute') {
    try {
      const dispute = await apiCall(`/disputes/${intent.refId}`, { cache: 'no-store' }, token)
      const bookingId = parsePositiveId(dispute?.bookingId ?? dispute?.booking_id)

      let bookingsList = null
      let matchedBooking = null
      if (bookingId !== null) {
        try {
          bookingsList = rowsOf(await apiCall('/bookings', { cache: 'no-store' }, token))
          matchedBooking = bookingsList.find(b => parsePositiveId(b.id) === bookingId) || null
        } catch (_) {
          matchedBooking =
            (Array.isArray(cachedBookings) &&
              cachedBookings.find(b => parsePositiveId(b.id) === bookingId)) ||
            null
        }
      }

      return {
        destination: 'bookings',
        bookingId,
        booking: matchedBooking || (bookingId ? { id: bookingId, status: 'DISPUTED' } : null),
        openDispute: true,
        complaintId: parsePositiveId(dispute?.id) ?? intent.refId,
        preloadedDispute: dispute,
        ...(Array.isArray(bookingsList) ? { bookingsList } : {}),
      }
    } catch (error) {
      if (error?.status === 403) {
        return {
          destination: 'notifications',
          notification: item,
          reason: 'forbidden',
          explanation: `Bạn không có quyền truy cập hồ sơ tranh chấp #${intent.refId}.`,
        }
      }
      if (error?.status === 404) {
        return {
          destination: 'notifications',
          notification: item,
          reason: 'target_deleted',
          explanation: `Hồ sơ tranh chấp #${intent.refId} không tồn tại hoặc đã bị xóa.`,
        }
      }
      return {
        destination: 'notifications',
        notification: item,
        reason: 'verification_failed',
        explanation: `Không thể tải hồ sơ tranh chấp #${intent.refId} (${error.message || 'Lỗi kết nối'}). Bạn có thể xem nội dung thông báo tại đây.`,
      }
    }
  }

  if (intent.kind === 'conversation') {
    try {
      const conversations = rowsOf(
        await apiCall('/conversations?page=0&size=100', { cache: 'no-store' }, token)
      )
      const matched = conversations.find(c => parsePositiveId(c.id) === intent.refId)
      if (matched) {
        return {
          destination: 'messages',
          conversation: { ...matched },
        }
      }
      // Not in top 100 inbox rows: check direct access to verify existence vs deleted/forbidden
      await apiCall(`/conversations/${intent.refId}/messages?size=1`, { cache: 'no-store' }, token)
      return {
        destination: 'messages',
        conversation: {
          id: intent.refId,
          customer_name: 'Khách hàng',
          service_name: `Hội thoại #${intent.refId}`,
        },
      }
    } catch (error) {
      if (error?.status === 404 || error?.status === 403 || error?.status === 409) {
        return {
          destination: 'notifications',
          notification: item,
          reason: 'target_deleted',
          explanation: `Cuộc trò chuyện #${intent.refId} không còn tồn tại hoặc không còn khả dụng.`,
        }
      }
      return {
        destination: 'notifications',
        notification: item,
        reason: 'verification_failed',
        explanation: `Không thể mở cuộc trò chuyện #${intent.refId} (${error.message || 'Lỗi kết nối'}). Bạn có thể xem nội dung thông báo tại đây.`,
      }
    }
  }

  if (intent.kind === 'wallet') {
    if (intent.subKind === 'withdrawal' && intent.refId !== null) {
      try {
        const withdrawals = rowsOf(
          await apiCall('/provider/wallet/withdrawals', { cache: 'no-store' }, token)
        )
        const exists = withdrawals.some(w => parsePositiveId(w.id) === intent.refId)
        if (!exists) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `Yêu cầu rút tiền #${intent.refId} không còn tồn tại hoặc đã bị xóa.`,
          }
        }
      } catch (error) {
        if (error?.status === 404 || error?.status === 403) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `Không thể truy cập thông tin yêu cầu rút tiền #${intent.refId}.`,
          }
        }
      }
    } else if (intent.subKind === 'payout' && intent.refId !== null) {
      try {
        const payouts = rowsOf(
          await apiCall('/provider/wallet/payouts', { cache: 'no-store' }, token)
        )
        const exists = payouts.some(
          p => parsePositiveId(p.id) === intent.refId || parsePositiveId(p.booking_id) === intent.refId
        )
        if (!exists) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `Giao dịch giải ngân #${intent.refId} không còn tồn tại.`,
          }
        }
      } catch (_) {}
    }
    return { destination: 'wallet' }
  }

  if (intent.kind === 'reviews') {
    if (intent.refId !== null) {
      try {
        const reviews = rowsOf(
          await apiCall('/provider/reviews', { cache: 'no-store' }, token)
        )
        const exists = reviews.some(r => parsePositiveId(r.id) === intent.refId)
        if (!exists) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `Đánh giá #${intent.refId} không còn tồn tại hoặc đã bị gỡ bỏ.`,
          }
        }
      } catch (error) {
        if (error?.status === 404 || error?.status === 403) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `Không thể mở thông tin đánh giá #${intent.refId}.`,
          }
        }
      }
    }
    return { destination: 'reviews' }
  }

  if (intent.kind === 'operations') {
    if (intent.refId !== null) {
      try {
        const records = rowsOf(await apiCall(intent.endpoint, { cache: 'no-store' }, token))
        const exists = records.some(r => parsePositiveId(r.id) === intent.refId)
        if (!exists) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `${intent.label} #${intent.refId} không còn tồn tại hoặc đã bị xóa.`,
          }
        }
      } catch (error) {
        if (error?.status === 404 || error?.status === 403) {
          return {
            destination: 'notifications',
            notification: item,
            reason: 'target_deleted',
            explanation: `Không thể truy cập ${intent.label.toLowerCase()} #${intent.refId}.`,
          }
        }
      }
    }
    return { destination: intent.page }
  }

  if (intent.kind === 'reports') {
    return { destination: 'reports' }
  }

  if (intent.kind === 'provider_profile') {
    try {
      const provider = await apiCall('/provider/me', { cache: 'no-store' }, token)
      const providerId = parsePositiveId(provider?.id)
      if (intent.refId !== null && providerId !== null && providerId !== intent.refId) {
        return {
          destination: 'notifications',
          notification: item,
          reason: 'target_deleted',
          explanation: 'Hồ sơ cơ sở liên kết không thuộc tài khoản hiện tại hoặc không còn tồn tại.',
        }
      }
      return { destination: 'provider_settings' }
    } catch (_) {
      return {
        destination: 'notifications',
        notification: item,
        reason: 'target_deleted',
        explanation: 'Không thể mở hồ sơ cơ sở liên kết lúc này. Bạn có thể xem chi tiết thông báo tại đây.',
      }
    }
  }

  return {
    destination: 'notifications',
    notification: item,
    reason: 'unsupported_type',
    explanation: 'Loại thông báo này chưa hỗ trợ mở màn hình riêng trên Provider Portal.',
  }
}
