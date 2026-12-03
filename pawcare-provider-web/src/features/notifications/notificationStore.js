import { api } from '../../shared/api'
import {
  countUnreadNotifications,
  getNotificationId,
  isNotificationRead,
  normalizeNotification,
  normalizeNotificationList,
  parsePositiveId,
  resolveNotificationNavigation,
} from './notificationModel'

const INITIAL_STATE = {
  notifications: [],
  unreadCount: 0,
  loading: false,
  refreshing: false,
  initialized: false,
  loadError: '',
  actionError: '',
  successMsg: '',
  selectedDetail: null,
}

/**
 * Framework-agnostic shared notification store used by `useNotificationCenter`
 * so Bell menu, Sidebar badge, Page header, and Trung tâm thông báo share a
 * single authoritative state machine.
 */
export function createNotificationStore({
  apiCall = api,
  getToken = () => '',
  getCachedBookings = () => [],
  onBookingsLoaded,
  successDurationMs = 3500,
} = {}) {
  let state = { ...INITIAL_STATE }
  let sessionEpoch = 0
  let markingAll = false
  let navigating = false
  let successTimer = null
  const inFlightReadIds = new Set()
  const listeners = new Set()

  function emit() {
    listeners.forEach(listener => listener(state))
  }

  function patch(partial) {
    const nextNotifications = partial.notifications ?? state.notifications
    state = {
      ...state,
      ...partial,
      notifications: nextNotifications,
      unreadCount: countUnreadNotifications(nextNotifications),
    }
    emit()
  }

  function setTemporarySuccess(message) {
    if (successTimer) clearTimeout(successTimer)
    patch({ successMsg: message })
    if (successDurationMs > 0) {
      successTimer = setTimeout(() => {
        successTimer = null
        patch({ successMsg: '' })
      }, successDurationMs)
    }
  }

  function resetSession() {
    sessionEpoch += 1
    inFlightReadIds.clear()
    markingAll = false
    navigating = false
    if (successTimer) {
      clearTimeout(successTimer)
      successTimer = null
    }
    state = { ...INITIAL_STATE }
    emit()
  }

  async function refreshNotifications({ silent = false, manual = false } = {}) {
    const token = getToken()
    if (!token) return []
    const epoch = sessionEpoch

    if (manual) patch({ refreshing: true })
    else if (!silent) patch({ loading: true })

    try {
      const raw = await apiCall('/notifications', { cache: 'no-store' }, token)
      if (epoch !== sessionEpoch) return state.notifications

      const normalized = normalizeNotificationList(raw, {
        inFlightReadIds,
        markingAll,
      })

      let nextSelected = state.selectedDetail
      if (nextSelected?.notification) {
        const targetId = getNotificationId(nextSelected.notification)
        if (targetId !== null) {
          const updated = normalized.find(n => getNotificationId(n) === targetId)
          if (updated) {
            nextSelected = { ...nextSelected, notification: updated }
          }
        }
      }

      patch({
        notifications: normalized,
        initialized: true,
        loading: false,
        refreshing: false,
        loadError: '',
        // Only clear actionError when the user explicitly triggers a manual sync
        actionError: manual ? '' : state.actionError,
        selectedDetail: nextSelected,
      })

      return normalized
    } catch (error) {
      if (epoch !== sessionEpoch) return state.notifications
      patch({
        loading: false,
        refreshing: false,
        ...(silent ? {} : { loadError: error.message || 'Không thể tải danh sách thông báo.' }),
      })
      throw error
    }
  }

  async function markRead(item) {
    const token = getToken()
    if (!token || !item) return true

    const epoch = sessionEpoch
    const id = getNotificationId(item)
    if (id === null) return true

    const canonical =
      state.notifications.find(n => getNotificationId(n) === id) || item

    if (isNotificationRead(canonical) || inFlightReadIds.has(id) || markingAll) {
      return true
    }

    inFlightReadIds.add(id)

    const optimisticList = state.notifications.map(n =>
      getNotificationId(n) === id ? normalizeNotification(n, { forceRead: true }) : n
    )
    const nextSelected =
      state.selectedDetail?.notification &&
      getNotificationId(state.selectedDetail.notification) === id
        ? {
            ...state.selectedDetail,
            notification: normalizeNotification(state.selectedDetail.notification, {
              forceRead: true,
            }),
          }
        : state.selectedDetail

    patch({
      notifications: optimisticList,
      actionError: '',
      selectedDetail: nextSelected,
    })

    try {
      const result = await apiCall(`/notifications/${id}/read`, { method: 'PUT' }, token)
      if (epoch !== sessionEpoch) return false

      inFlightReadIds.delete(id)

      const serverUnread =
        result && result.unreadCount !== undefined
          ? result.unreadCount === 0 || result.unreadCount === '0'
            ? 0
            : parsePositiveId(result.unreadCount)
          : null

      if (
        serverUnread !== null &&
        inFlightReadIds.size === 0 &&
        !markingAll &&
        serverUnread !== state.unreadCount
      ) {
        refreshNotifications({ silent: true }).catch(() => {})
      }
      return true
    } catch (error) {
      if (epoch !== sessionEpoch) return false

      inFlightReadIds.delete(id)

      const rolledBack = state.notifications.map(n =>
        getNotificationId(n) === id ? { ...n, is_read: false } : n
      )
      const rolledSelected =
        state.selectedDetail?.notification &&
        getNotificationId(state.selectedDetail.notification) === id
          ? {
              ...state.selectedDetail,
              notification: { ...state.selectedDetail.notification, is_read: false },
            }
          : state.selectedDetail

      patch({
        notifications: rolledBack,
        selectedDetail: rolledSelected,
        actionError: `Không thể đánh dấu đã đọc thông báo: ${error.message || 'Vui lòng thử lại.'}`,
      })

      refreshNotifications({ silent: true }).catch(() => {})
      return false
    }
  }

  async function markAllRead() {
    const token = getToken()
    if (!token || markingAll) return false
    if (state.unreadCount === 0) return true

    const epoch = sessionEpoch
    const snapshot = state.notifications.map(n => ({ ...n }))
    const snapshotSelected = state.selectedDetail

    markingAll = true

    const optimisticList = state.notifications.map(n =>
      normalizeNotification(n, { forceRead: true })
    )
    const nextSelected = state.selectedDetail?.notification
      ? {
          ...state.selectedDetail,
          notification: normalizeNotification(state.selectedDetail.notification, {
            forceRead: true,
          }),
        }
      : state.selectedDetail

    patch({
      notifications: optimisticList,
      actionError: '',
      selectedDetail: nextSelected,
    })

    try {
      const result = await apiCall('/notifications/read-all', { method: 'PUT' }, token)
      if (epoch !== sessionEpoch) return false

      markingAll = false
      inFlightReadIds.clear()
      setTemporarySuccess('Đã đánh dấu tất cả thông báo là đã đọc!')

      const serverUnread =
        result && result.unreadCount !== undefined
          ? result.unreadCount === 0 || result.unreadCount === '0'
            ? 0
            : parsePositiveId(result.unreadCount)
          : null

      if (serverUnread !== null && serverUnread > 0) {
        refreshNotifications({ silent: true }).catch(() => {})
      }
      return true
    } catch (error) {
      if (epoch !== sessionEpoch) return false

      markingAll = false
      patch({
        notifications: snapshot,
        selectedDetail: snapshotSelected,
        actionError: `Không thể đánh dấu tất cả đã đọc: ${error.message || 'Vui lòng thử lại.'}`,
      })

      refreshNotifications({ silent: true }).catch(() => {})
      return false
    }
  }

  async function openNotification(item, { onNavigate } = {}) {
    if (!item || navigating) return null
    const token = getToken()
    const epoch = sessionEpoch
    navigating = true

    const targetId = getNotificationId(item)
    const canonical =
      (targetId !== null &&
        state.notifications.find(n => getNotificationId(n) === targetId)) ||
      normalizeNotification(item)

    // Optimistically mark unread notification read in UI and persist in background
    if (!isNotificationRead(canonical)) {
      markRead(canonical)
    }

    try {
      const outcome = await resolveNotificationNavigation(canonical, {
        apiCall,
        token,
        cachedBookings: getCachedBookings(),
      })
      if (epoch !== sessionEpoch) return null

      if (Array.isArray(outcome.bookingsList) && onBookingsLoaded) {
        onBookingsLoaded(outcome.bookingsList)
      }

      if (outcome.destination === 'notifications') {
        const latestItem =
          (targetId !== null &&
            state.notifications.find(n => getNotificationId(n) === targetId)) ||
          canonical
        patch({
          selectedDetail: {
            notification: latestItem,
            reason: outcome.reason,
            explanation: outcome.explanation,
          },
        })
      } else if (state.selectedDetail !== null) {
        patch({ selectedDetail: null })
      }

      onNavigate?.(outcome)
      return outcome
    } finally {
      navigating = false
    }
  }

  return {
    getState: () => state,
    subscribe: listener => {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    refreshNotifications,
    markRead,
    markAllRead,
    openNotification,
    clearActionError: () => patch({ actionError: '' }),
    clearSelectedDetail: () => patch({ selectedDetail: null }),
    resetSession,
  }
}
