import { useEffect, useMemo, useState } from 'react'
import { dateTime } from '../../shared/format'
import { Empty, ErrorState, Loading } from '../../shared/ui'
import { Icons } from '../../shared/icons'
import {
  countUnreadNotifications,
  getNotificationId,
  isBookingNotification,
  isDisputeNotification,
  isNotificationRead,
} from './notificationModel'
import { useNotificationCenter } from './useNotificationCenter'

export default function Notifications({
  token,
  notifications: externalNotifications = null,
  unreadCount: externalUnreadCount,
  loading: externalLoading,
  refreshing: externalRefreshing,
  loadError: externalLoadError,
  actionError: externalActionError,
  successMsg: externalSuccessMsg,
  selectedDetail: externalSelectedDetail,
  onRefresh,
  onReadAll,
  onOpenNotification,
  onDismissDetail,
  onClearActionError,
  onBooking = () => {},
}) {
  const isControlled = Array.isArray(externalNotifications)
  const fallbackCenter = useNotificationCenter({ token: isControlled ? '' : token })

  const [tab, setTab] = useState('all') // 'all' | 'unread'

  useEffect(() => {
    if (!isControlled && token) {
      fallbackCenter.refreshNotifications().catch(() => {})
    }
  }, [isControlled, token])

  const rows = isControlled ? externalNotifications : fallbackCenter.notifications
  const loading = isControlled ? Boolean(externalLoading) : fallbackCenter.loading
  const refreshing = isControlled ? Boolean(externalRefreshing) : fallbackCenter.refreshing
  const loadError = isControlled ? externalLoadError || '' : fallbackCenter.loadError
  const actionError = isControlled ? externalActionError || '' : fallbackCenter.actionError
  const successMsg = isControlled ? externalSuccessMsg || '' : fallbackCenter.successMsg
  const selectedDetail = isControlled ? externalSelectedDetail : fallbackCenter.selectedDetail

  const unreadCount = useMemo(() => {
    if (isControlled && typeof externalUnreadCount === 'number') {
      return externalUnreadCount
    }
    return countUnreadNotifications(rows)
  }, [isControlled, externalUnreadCount, rows])

  const filteredRows = useMemo(() => {
    if (tab === 'unread') return rows.filter(r => !isNotificationRead(r))
    return rows
  }, [rows, tab])

  const handleRefresh = (manual = true) => {
    if (onRefresh) return onRefresh({ manual })
    return fallbackCenter.refreshNotifications({ manual }).catch(() => {})
  }

  const handleReadAll = () => {
    if (onReadAll) return onReadAll()
    return fallbackCenter.markAllRead()
  }

  const handleOpenRow = item => {
    if (onOpenNotification) {
      return onOpenNotification(item)
    }
    return fallbackCenter.openNotification(item, {
      onNavigate: outcome => {
        if (outcome?.destination === 'bookings') onBooking(outcome.bookingId)
      },
    })
  }

  const handleDismissDetail = () => {
    if (onDismissDetail) onDismissDetail()
    else fallbackCenter.clearSelectedDetail()
  }

  const handleClearActionError = () => {
    if (onClearActionError) onClearActionError()
    else fallbackCenter.clearActionError()
  }

  const getNotificationIcon = n => {
    const refType = String(n?.reference_type ?? n?.referenceType ?? '').toUpperCase()
    const notifType = String(n?.notification_type ?? n?.notificationType ?? '').toUpperCase()
    const t = String(n?.title || '').toLowerCase()

    if (refType === 'CONVERSATION' || notifType === 'CHAT_MESSAGE' || notifType === 'CHAT') {
      return <Icons.Chat size={18} className="text-primary" />
    }
    if (
      refType === 'WALLET' ||
      refType === 'WITHDRAWAL' ||
      refType === 'PAYOUT' ||
      notifType === 'WITHDRAWAL' ||
      t.includes('ví') ||
      t.includes('rút tiền') ||
      t.includes('giải ngân')
    ) {
      return <Icons.Wallet size={18} className="text-emerald" />
    }
    if (isDisputeNotification(n)) {
      return <Icons.Shield size={18} className="text-amber" />
    }
    if (refType === 'ESCROW' || t.includes('escrow') || t.includes('bảo chứng')) {
      return <Icons.Shield size={18} className="text-teal" />
    }
    if (refType === 'REVIEW' || notifType === 'REVIEW' || t.includes('đánh giá') || t.includes('review')) {
      return <Icons.Reviews size={18} className="text-amber" />
    }
    if (refType === 'PROVIDER' || notifType === 'PROVIDER_APPROVAL') {
      return <Icons.Building size={18} className="text-teal" />
    }
    if (isBookingNotification(n)) {
      return <Icons.Bookings size={18} className="text-primary" />
    }
    return <Icons.Bell size={18} className="text-primary" />
  }

  const selectedId = selectedDetail?.notification
    ? getNotificationId(selectedDetail.notification)
    : null

  return (
    <div className="notifications-page-container">
      {/* Header */}
      <header className="page-header">
        <div className="page-header-left">
          <div className="page-title-row">
            <h1 className="page-title">Trung tâm thông báo</h1>
            {unreadCount > 0 ? (
              <span className="badge badge-warning">
                <span className="badge-dot" />
                {unreadCount} chưa đọc
              </span>
            ) : (
              <span className="badge badge-success">
                <span className="badge-dot" />
                Đã đọc tất cả
              </span>
            )}
          </div>
          <p className="page-subtitle">
            Cập nhật biến động lịch hẹn, tin nhắn khách hàng, giải ngân Escrow và đánh giá dịch vụ.
          </p>
        </div>
        <div className="page-header-actions">
          {unreadCount > 0 && (
            <button
              type="button"
              className="btn-secondary"
              onClick={handleReadAll}
            >
              <Icons.Check size={16} />
              <span>Đọc tất cả</span>
            </button>
          )}
          <button
            type="button"
            className="btn-secondary"
            onClick={() => handleRefresh(true)}
            disabled={refreshing || loading}
          >
            <Icons.Refresh size={16} className={refreshing ? 'animate-spin' : ''} />
            <span>Làm mới</span>
          </button>
        </div>
      </header>

      {loadError && <ErrorState error={loadError} retry={() => handleRefresh(true)} />}

      {actionError && (
        <div className="error-alert" role="alert" style={{ marginBottom: '16px' }}>
          <div className="error-alert-icon">
            <Icons.AlertCircle size={20} />
          </div>
          <div className="error-alert-content">
            <strong>Lỗi cập nhật trạng thái:</strong> {actionError}
          </div>
          <div style={{ display: 'flex', gap: '8px', alignItems: 'center' }}>
            <button
              type="button"
              className="error-alert-retry"
              onClick={() => handleRefresh(true)}
            >
              <Icons.Refresh size={14} /> Đồng bộ lại
            </button>
            <button
              type="button"
              className="btn-ghost btn-sm"
              aria-label="Đóng thông báo lỗi"
              onClick={handleClearActionError}
            >
              <Icons.Close size={14} />
            </button>
          </div>
        </div>
      )}

      {successMsg && (
        <div className="success-alert" style={{ marginBottom: '16px' }}>
          <Icons.CheckCircle size={18} />
          <span>{successMsg}</span>
        </div>
      )}

      {/* Selected Notification Detail View (when missing reference, unsupported type, or deleted target) */}
      {selectedDetail?.notification && (
        <section
          className="panel notification-detail-panel"
          aria-live="polite"
          style={{ marginBottom: '16px' }}
        >
          <div className="notification-detail-header">
            <div className="notification-detail-heading">
              <div className="notification-icon-wrapper">
                {getNotificationIcon(selectedDetail.notification)}
              </div>
              <div>
                <div className="notification-title-line">
                  <strong className="notification-title-text">
                    {selectedDetail.notification.title || 'Chi tiết thông báo'}
                  </strong>
                  <span
                    className={`badge ${
                      isNotificationRead(selectedDetail.notification)
                        ? 'badge-neutral'
                        : 'badge-warning'
                    }`}
                  >
                    {isNotificationRead(selectedDetail.notification) ? 'Đã đọc' : 'Chưa đọc'}
                  </span>
                </div>
                <span className="notification-time-text">
                  <Icons.Clock size={12} />
                  {dateTime(selectedDetail.notification.created_at)}
                </span>
              </div>
            </div>
            <button
              type="button"
              className="btn-ghost btn-sm"
              onClick={handleDismissDetail}
              aria-label="Đóng chi tiết thông báo"
            >
              <Icons.Close size={15} />
              <span>Đóng</span>
            </button>
          </div>

          <p className="notification-detail-body">
            {selectedDetail.notification.content || 'Không có nội dung chi tiết.'}
          </p>

          {selectedDetail.explanation && (
            <div className="modal-callout note-callout notification-detail-note">
              <div className="callout-header">
                <Icons.AlertCircle size={15} />
                <strong>Lưu ý điều hướng:</strong>
              </div>
              <p className="callout-text">{selectedDetail.explanation}</p>
            </div>
          )}
        </section>
      )}

      {/* Filter Tabs */}
      <div className="filter-panel" style={{ marginBottom: '16px' }}>
        <div className="filter-pills">
          <button
            type="button"
            className={`filter-pill ${tab === 'all' ? 'active' : ''}`}
            onClick={() => setTab('all')}
          >
            Tất cả ({rows.length})
          </button>
          <button
            type="button"
            className={`filter-pill ${tab === 'unread' ? 'active' : ''}`}
            onClick={() => setTab('unread')}
          >
            Chưa đọc ({unreadCount})
          </button>
        </div>
      </div>

      {/* Notifications List */}
      <section className="panel">
        {loading && rows.length === 0 ? (
          <Loading />
        ) : filteredRows.length > 0 ? (
          <div className="notification-items-list">
            {filteredRows.map(x => {
              const unread = !isNotificationRead(x)
              const rowId = getNotificationId(x)
              const isSelected = selectedId !== null && rowId === selectedId
              const showDisputeBtn = isDisputeNotification(x)
              const showBookingBtn = !showDisputeBtn && isBookingNotification(x)

              return (
                <div
                  key={x.id}
                  role="button"
                  tabIndex={0}
                  aria-label={`${x.title || 'Thông báo'} - ${unread ? 'Chưa đọc' : 'Đã đọc'}`}
                  className={`notification-row-item ${unread ? 'unread' : 'read'} ${
                    isSelected ? 'selected' : ''
                  }`}
                  onClick={() => handleOpenRow(x)}
                  onKeyDown={e => {
                    if (e.target !== e.currentTarget) return
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault()
                      handleOpenRow(x)
                    }
                  }}
                >
                  <div className="notification-icon-wrapper">
                    {getNotificationIcon(x)}
                  </div>

                  <div className="notification-content-box">
                    <div className="notification-title-line">
                      <strong className="notification-title-text">{x.title}</strong>
                      {unread && <span className="unread-dot" title="Chưa đọc" />}
                    </div>
                    <p className="notification-desc-text">{x.content}</p>
                    <span className="notification-time-text">
                      <Icons.Clock size={12} />
                      {dateTime(x.created_at)}
                    </span>
                  </div>

                  {(showDisputeBtn || showBookingBtn) && (
                    <div className="notification-actions-group">
                      <button
                        type="button"
                        className="btn-secondary btn-sm"
                        onClick={e => {
                          e.stopPropagation()
                          handleOpenRow(x)
                        }}
                      >
                        {showDisputeBtn ? <Icons.Shield size={13} /> : <Icons.Bookings size={13} />}
                        <span>{showDisputeBtn ? 'Xem tranh chấp' : 'Xem booking'}</span>
                      </button>
                    </div>
                  )}
                </div>
              )
            })}
          </div>
        ) : (
          <Empty
            icon={<Icons.Bell size={40} />}
            title={
              tab === 'unread'
                ? 'Tuyệt vời! Bạn không có thông báo chưa đọc nào.'
                : 'Chưa có thông báo nào'
            }
            note="Thông báo mới về booking, tin nhắn, giải ngân và đánh giá sẽ hiển thị tại đây."
          />
        )}
      </section>
    </div>
  )
}
