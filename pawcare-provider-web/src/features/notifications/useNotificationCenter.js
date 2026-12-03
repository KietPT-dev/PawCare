import { useEffect, useRef, useSyncExternalStore } from 'react'
import { api } from '../../shared/api'
import { createNotificationStore } from './notificationStore'

function extractJwtSubject(jwt) {
  if (!jwt || typeof jwt !== 'string') return ''
  try {
    const parts = jwt.split('.')
    if (parts.length < 2) return jwt
    const payload = JSON.parse(atob(parts[1]))
    return String(payload?.sub ?? payload?.profileId ?? '')
  } catch (_) {
    return jwt
  }
}

export function useNotificationCenter({ token, cachedBookings = [], onBookingsLoaded }) {
  const tokenRef = useRef(token)
  const bookingsRef = useRef(cachedBookings)
  const onBookingsLoadedRef = useRef(onBookingsLoaded)

  tokenRef.current = token
  bookingsRef.current = cachedBookings
  onBookingsLoadedRef.current = onBookingsLoaded

  const storeRef = useRef(null)
  if (!storeRef.current) {
    storeRef.current = createNotificationStore({
      apiCall: api,
      getToken: () => tokenRef.current,
      getCachedBookings: () => bookingsRef.current,
      onBookingsLoaded: list => onBookingsLoadedRef.current?.(list),
    })
  }
  const store = storeRef.current

  const prevTokenRef = useRef(token)
  useEffect(() => {
    if (prevTokenRef.current !== token) {
      const prevSub = extractJwtSubject(prevTokenRef.current)
      const nextSub = extractJwtSubject(token)
      prevTokenRef.current = token
      if (!token || (prevSub && nextSub && prevSub !== nextSub)) {
        store.resetSession()
      }
    }
  }, [token, store])

  useEffect(() => {
    return () => {
      store.resetSession()
    }
  }, [store])

  const state = useSyncExternalStore(store.subscribe, store.getState, store.getState)

  return {
    ...state,
    refreshNotifications: store.refreshNotifications,
    markRead: store.markRead,
    markAllRead: store.markAllRead,
    openNotification: store.openNotification,
    clearActionError: store.clearActionError,
    clearSelectedDetail: store.clearSelectedDetail,
    resetSession: store.resetSession,
  }
}
