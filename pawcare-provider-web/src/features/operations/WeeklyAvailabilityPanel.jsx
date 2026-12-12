import { useCallback, useEffect, useMemo, useState } from 'react'
import { api, rowsOf } from '../../shared/api'
import { dateTime } from '../../shared/format'
import { Empty, ErrorState, Loading, Modal, Status } from '../../shared/ui'
import { Icons } from '../../shared/icons'
import {
  ISO_WEEKDAYS,
  buildWeeklyShiftFormValues,
  normalizeStaffList,
  normalizeWeeklyShifts,
  resolveProviderProfileMeta,
  resolveScheduleStaffLabel,
  translateWeeklyApiError,
  validateWeeklyShiftForm,
  weekdayLabel,
} from './operationsModel'

export default function WeeklyAvailabilityPanel({
  mode = 'shop',
  token,
  providerProfile = null,
  onProviderUpdated,
  onOpenStaff,
}) {
  const isShop = mode !== 'individual'

  const [shifts, setShifts] = useState([])
  const [staffList, setStaffList] = useState([])
  const [legacySchedules, setLegacySchedules] = useState([])
  const [showLegacy, setShowLegacy] = useState(false)
  const [liveProvider, setLiveProvider] = useState(providerProfile)

  const [loading, setLoading] = useState(true)
  const [refreshing, setRefreshing] = useState(false)
  const [error, setError] = useState('')
  const [successMsg, setSuccessMsg] = useState('')

  const [selectedStaffFilter, setSelectedStaffFilter] = useState('ALL')
  const [togglingShiftId, setTogglingShiftId] = useState(null)
  const [deletingShiftId, setDeletingShiftId] = useState(null)

  const [acceptingBusy, setAcceptingBusy] = useState(false)
  const [acceptingError, setAcceptingError] = useState('')

  const [editing, setEditing] = useState(null)
  const [formValues, setFormValues] = useState({})
  const [modalError, setModalError] = useState('')
  const [submitting, setSubmitting] = useState(false)

  useEffect(() => {
    if (providerProfile) {
      setLiveProvider(providerProfile)
    }
  }, [providerProfile])

  const flashSuccess = useCallback(msg => {
    setSuccessMsg(msg)
    window.setTimeout(() => {
      setSuccessMsg(current => (current === msg ? '' : current))
    }, 4500)
  }, [])

  const loadAll = useCallback(
    async (isManual = false) => {
      if (!token) return
      if (isManual) setRefreshing(true)
      else setLoading(true)

      try {
        if (isShop) {
          const [shiftRes, staffRes, legacyRes] = await Promise.all([
            api('/provider/weekly-availability', {}, token),
            api('/provider/staff', {}, token),
            api('/provider/schedules', {}, token).catch(() => []),
          ])
          setShifts(normalizeWeeklyShifts(shiftRes))
          setStaffList(normalizeStaffList(staffRes))
          setLegacySchedules(rowsOf(legacyRes))
        } else {
          const [shiftRes, meRes] = await Promise.all([
            api('/provider/weekly-availability', {}, token),
            api('/provider/me', {}, token),
          ])
          setShifts(normalizeWeeklyShifts(shiftRes))
          if (meRes && typeof meRes === 'object') {
            setLiveProvider(meRes)
            onProviderUpdated?.(meRes)
          }
        }
        setError('')
      } catch (e) {
        setError(translateWeeklyApiError(e, 'Không thể tải dữ liệu lịch hằng tuần.'))
      } finally {
        setLoading(false)
        setRefreshing(false)
      }
    },
    [isShop, token, onProviderUpdated]
  )

  useEffect(() => {
    setEditing(null)
    setModalError('')
    setAcceptingError('')
    setSelectedStaffFilter('ALL')
    loadAll(false)
  }, [mode, token, loadAll])

  const activeStaff = useMemo(() => staffList.filter(s => s.active), [staffList])

  const providerMeta = useMemo(
    () => resolveProviderProfileMeta(liveProvider),
    [liveProvider]
  )

  const openAddModal = ({ staffId = '', weekday = 1 } = {}) => {
    const fallbackStaff =
      staffId ||
      (selectedStaffFilter !== 'ALL' ? selectedStaffFilter : activeStaff[0]?.id || '')
    setFormValues(
      buildWeeklyShiftFormValues(
        {},
        { isShop, defaultStaffId: fallbackStaff, defaultWeekday: weekday }
      )
    )
    setModalError('')
    setEditing({})
  }

  const openEditModal = shift => {
    setFormValues(
      buildWeeklyShiftFormValues(shift, {
        isShop,
        defaultStaffId: shift.staffKey,
        defaultWeekday: shift.weekday,
      })
    )
    setModalError('')
    setEditing(shift)
  }

  const closeModal = () => {
    if (submitting) return
    setEditing(null)
    setModalError('')
  }

  const updateField = (key, value) => {
    setFormValues(prev => ({ ...prev, [key]: value }))
    if (modalError) setModalError('')
  }

  const handleSaveShift = async e => {
    e.preventDefault()
    setModalError('')

    const check = validateWeeklyShiftForm(formValues, {
      isShop,
      existingShifts: shifts,
      editingId: editing?.id ?? null,
    })
    if (check.error) {
      setModalError(check.error)
      return
    }

    setSubmitting(true)
    try {
      const targetPath = editing?.id
        ? `/provider/weekly-availability/${editing.id}`
        : '/provider/weekly-availability'
      await api(
        targetPath,
        {
          method: editing?.id ? 'PUT' : 'POST',
          body: JSON.stringify(check.payload),
        },
        token
      )
      setEditing(null)
      setModalError('')
      flashSuccess(
        editing?.id
          ? 'Đã cập nhật khoảng lịch tuần thành công.'
          : 'Đã thêm khoảng lịch lặp hằng tuần mới.'
      )
      await loadAll(true)
    } catch (err) {
      const msg = translateWeeklyApiError(err)
      setModalError(msg)
      if (err?.status === 404 || err?.status === 409) {
        loadAll(true)
      }
    } finally {
      setSubmitting(false)
    }
  }

  const handleToggleShift = async shift => {
    if (togglingShiftId !== null) return
    const nextActive = !shift.active

    if (nextActive) {
      const precheck = validateWeeklyShiftForm(
        {
          staffId: shift.staffKey,
          weekday: shift.weekday,
          startTime: shift.apiStartTime,
          endTime: shift.apiEndTime,
          active: true,
        },
        { isShop, existingShifts: shifts, editingId: shift.id }
      )
      if (precheck.error) {
        setError(precheck.error)
        return
      }
    }

    setTogglingShiftId(shift.id)
    setError('')
    try {
      await api(
        `/provider/weekly-availability/${shift.id}`,
        {
          method: 'PUT',
          body: JSON.stringify({
            staffId: isShop ? shift.staffId : null,
            weekday: shift.weekday,
            startTime: shift.apiStartTime,
            endTime: shift.apiEndTime,
            active: nextActive,
          }),
        },
        token
      )
      flashSuccess(
        nextActive
          ? `Đã bật khung giờ ${shift.startTime}–${shift.endTime} (${weekdayLabel(shift.weekday)}).`
          : `Đã tạm tắt khung giờ ${shift.startTime}–${shift.endTime} (${weekdayLabel(shift.weekday)}).`
      )
      await loadAll(true)
    } catch (err) {
      setError(translateWeeklyApiError(err))
      await loadAll(true)
    } finally {
      setTogglingShiftId(null)
    }
  }

  const handleDeleteShift = async shift => {
    if (deletingShiftId !== null) return
    const ok = window.confirm(
      `Xóa khung giờ ${shift.startTime}–${shift.endTime} (${weekdayLabel(shift.weekday)})?\nCác booking đã đặt trước đó sẽ không bị thay đổi.`
    )
    if (!ok) return

    setDeletingShiftId(shift.id)
    setError('')
    try {
      await api(`/provider/weekly-availability/${shift.id}`, { method: 'DELETE' }, token)
      flashSuccess(
        `Đã xóa khung giờ ${shift.startTime}–${shift.endTime} (${weekdayLabel(shift.weekday)}).`
      )
      await loadAll(true)
    } catch (err) {
      setError(translateWeeklyApiError(err))
      await loadAll(true)
    } finally {
      setDeletingShiftId(null)
    }
  }

  const handleToggleAcceptingBookings = async () => {
    if (acceptingBusy || providerMeta.acceptingBookings === null) return
    const nextValue = !providerMeta.acceptingBookings
    setAcceptingBusy(true)
    setAcceptingError('')
    try {
      const res = await api(
        '/provider/accepting-bookings',
        {
          method: 'PUT',
          body: JSON.stringify({ accepting: nextValue }),
        },
        token
      )
      const confirmed =
        typeof res?.accepting === 'boolean' ? res.accepting : nextValue
      const updatedProfile = {
        ...(liveProvider || {}),
        accepting_bookings: confirmed,
        acceptingBookings: confirmed,
      }
      setLiveProvider(updatedProfile)
      onProviderUpdated?.(updatedProfile)
      flashSuccess(
        confirmed
          ? 'Đã mở nhận khách đặt lịch mới.'
          : 'Đã chuyển sang Tạm đóng — ngừng nhận booking mới.'
      )
      // Re-sync full profile from server to guarantee cross-device accuracy
      const freshMe = await api('/provider/me', {}, token).catch(() => null)
      if (freshMe) {
        setLiveProvider(freshMe)
        onProviderUpdated?.(freshMe)
      }
    } catch (err) {
      setAcceptingError(
        translateWeeklyApiError(
          err,
          'Không thể cập nhật trạng thái nhận khách. Vui lòng thử lại.'
        )
      )
    } finally {
      setAcceptingBusy(false)
    }
  }

  const displayedStaffMembers = useMemo(() => {
    if (!isShop) return []
    const staffIdsInShifts = new Set(
      shifts.filter(s => s.staffId !== null).map(s => String(s.staffId))
    )
    const relevant = staffList.filter(
      s => s.active || staffIdsInShifts.has(String(s.id))
    )
    if (selectedStaffFilter === 'ALL') return relevant
    return relevant.filter(s => String(s.id) === String(selectedStaffFilter))
  }, [isShop, staffList, shifts, selectedStaffFilter])

  const renderDayRows = (dayShiftsMap, staffIdForQuickAdd = '') => (
    <div className="weekly-days-list">
      {ISO_WEEKDAYS.map(day => {
        const dayShifts = dayShiftsMap.get(day.value) || []
        const activeCount = dayShifts.filter(s => s.active).length
        return (
          <div
            key={day.value}
            className={`weekly-day-row ${activeCount > 0 ? 'has-active' : 'is-off'}`}
          >
            <div className="weekly-day-label-col">
              <span className="weekly-day-pill">{day.shortLabel}</span>
              <div>
                <strong className="weekly-day-name">{day.label}</strong>
                <span className="weekly-day-sub">
                  {dayShifts.length === 0
                    ? 'Nghỉ / Chưa mở ca'
                    : `${activeCount}/${dayShifts.length} ca đang bật`}
                </span>
              </div>
            </div>

            <div className="weekly-intervals-col">
              {dayShifts.length === 0 ? (
                <span className="weekly-empty-hint">
                  Chưa thiết lập khung giờ nhận khách
                </span>
              ) : (
                <div className="weekly-interval-chips">
                  {dayShifts.map(shift => {
                    const busy =
                      togglingShiftId === shift.id || deletingShiftId === shift.id
                    return (
                      <div
                        key={shift.id}
                        className={`weekly-shift-card ${shift.active ? 'active' : 'inactive'}`}
                      >
                        <div className="weekly-shift-time-wrap">
                          <Icons.Clock size={14} className="text-teal" />
                          <strong className="weekly-shift-time">
                            {shift.startTime} – {shift.endTime}
                          </strong>
                          <span
                            className={`badge ${shift.active ? 'badge-success' : 'badge-neutral'}`}
                          >
                            {shift.active ? 'Đang bật' : 'Tạm tắt'}
                          </span>
                        </div>

                        <div className="weekly-shift-controls">
                          <button
                            type="button"
                            role="switch"
                            aria-checked={shift.active}
                            aria-label={`${shift.active ? 'Tắt' : 'Bật'} ca ${shift.startTime}–${shift.endTime} ${day.label}`}
                            className={`paw-switch ${shift.active ? 'on' : 'off'}`}
                            disabled={busy}
                            onClick={() => handleToggleShift(shift)}
                            title={
                              shift.active
                                ? 'Đang bật lặp hằng tuần — bấm để tạm tắt'
                                : 'Đang tạm tắt — bấm để bật lại'
                            }
                          >
                            <span className="paw-switch-thumb" />
                          </button>

                          <button
                            type="button"
                            className="btn-secondary btn-sm"
                            disabled={busy}
                            onClick={() => openEditModal(shift)}
                            title="Sửa khung giờ"
                          >
                            <Icons.Edit size={13} />
                            <span>Sửa</span>
                          </button>

                          <button
                            type="button"
                            className="btn-ghost-danger btn-sm"
                            disabled={busy}
                            onClick={() => handleDeleteShift(shift)}
                            aria-label={`Xóa ca ${shift.startTime}–${shift.endTime} ${day.label}`}
                            title="Xóa khung giờ"
                          >
                            <Icons.Trash size={13} />
                          </button>
                        </div>
                      </div>
                    )
                  })}
                </div>
              )}
            </div>

            <div className="weekly-day-action-col">
              <button
                type="button"
                className="btn-secondary btn-sm"
                onClick={() =>
                  openAddModal({ staffId: staffIdForQuickAdd, weekday: day.value })
                }
                disabled={isShop && !staffIdForQuickAdd && activeStaff.length === 0}
              >
                <Icons.Plus size={14} />
                <span>Thêm giờ</span>
              </button>
            </div>
          </div>
        )
      })}
    </div>
  )

  const individualByDay = useMemo(() => {
    const map = new Map()
    ISO_WEEKDAYS.forEach(d => map.set(d.value, []))
    shifts
      .filter(s => s.staffId === null)
      .forEach(s => {
        if (!map.has(s.weekday)) map.set(s.weekday, [])
        map.get(s.weekday).push(s)
      })
    return map
  }, [shifts])

  const currentEditStaffMissing =
    isShop &&
    Boolean(editing?.id) &&
    Boolean(formValues.staffId) &&
    !activeStaff.some(m => String(m.id) === String(formValues.staffId))

  const matchedInactiveStaff = currentEditStaffMissing
    ? staffList.find(m => String(m.id) === String(formValues.staffId))
    : null

  return (
    <div className="operations-page-container">
      {/* Page Header */}
      <header className="page-header">
        <div className="page-header-left">
          <div className="page-title-row">
            <h1 className="page-title">
              {isShop ? 'Lịch làm việc định kỳ theo tuần' : 'Lịch nhận khách hằng tuần'}
            </h1>
            <span className="badge badge-neutral">
              {shifts.length} khoảng lịch
            </span>
          </div>
          <p className="page-subtitle">
            {isShop
              ? 'Thiết lập khung giờ làm việc lặp lại mỗi tuần cho từng nhân viên đang hoạt động (hỗ trợ nhiều ca trong cùng một ngày).'
              : 'Thiết lập khung giờ rảnh lặp lại mỗi tuần và chủ động bật/tắt trạng thái nhận booking mới.'}
          </p>
        </div>

        <div className="page-header-actions">
          <button
            type="button"
            className="btn-secondary"
            onClick={() => loadAll(true)}
            disabled={loading || refreshing}
          >
            <Icons.Refresh size={16} className={refreshing ? 'animate-spin' : ''} />
            <span>{refreshing ? 'Đang tải…' : 'Làm mới'}</span>
          </button>
          <button
            type="button"
            className="btn-primary"
            onClick={() => openAddModal({})}
            disabled={loading || (isShop && activeStaff.length === 0)}
          >
            <Icons.Plus size={16} />
            <span>{isShop ? 'Thêm ca tuần' : 'Thêm khung giờ rảnh'}</span>
          </button>
        </div>
      </header>

      {/* Recurrence & Non-retroactive Booking Notice */}
      <div className="weekly-info-banner" role="note">
        <div className="weekly-info-icon">
          <Icons.Calendar size={18} />
        </div>
        <div className="weekly-info-text">
          <strong>Lịch lặp tự động mỗi tuần (múi giờ Asia/Ho_Chi_Minh)</strong>
          <p>
            Các khung giờ đang bật sẽ tự động áp dụng cho tuần hiện tại và các tuần kế tiếp.
            Việc sửa, tắt hoặc xóa khoảng lịch chỉ ảnh hưởng tới lượt đặt mới —{' '}
            <strong>không tự thay đổi hay hủy các booking đã tồn tại</strong>.
          </p>
        </div>
      </div>

      {/* Individual Provider Accepting Bookings Switch Card */}
      {!isShop && (
        <section className="panel accepting-bookings-panel">
          <div className="accepting-bookings-row">
            <div className="accepting-bookings-info">
              <div className="accepting-title-line">
                <h3 className="panel-title">Trạng thái nhận đặt lịch</h3>
                {providerMeta.acceptingBookings === null ? (
                  <span className="badge badge-neutral">Đang đồng bộ…</span>
                ) : providerMeta.acceptingBookings ? (
                  <span className="badge badge-success">
                    <span className="badge-dot" />
                    Đang nhận khách
                  </span>
                ) : (
                  <span className="badge badge-warning">
                    <span className="badge-dot" />
                    Tạm đóng
                  </span>
                )}
              </div>
              <p className="panel-subtitle">
                Khi chuyển sang <strong>Tạm đóng</strong>, khách hàng vẫn xem được thông tin của bạn nhưng hệ thống sẽ ngăn tạo booking mới. Các booking đã đặt trước đó vẫn cần được xử lý đúng hẹn.
              </p>
            </div>

            <div className="accepting-switch-box">
              <button
                type="button"
                role="switch"
                aria-checked={Boolean(providerMeta.acceptingBookings)}
                aria-label="Bật hoặc tắt nhận đặt lịch mới"
                className={`paw-switch paw-switch-lg ${providerMeta.acceptingBookings ? 'on' : 'off'}`}
                disabled={loading || acceptingBusy || providerMeta.acceptingBookings === null}
                onClick={handleToggleAcceptingBookings}
              >
                <span className="paw-switch-thumb" />
              </button>
              <span className="accepting-switch-caption">
                {acceptingBusy
                  ? 'Đang lưu…'
                  : providerMeta.acceptingBookings === null
                    ? 'Đang tải…'
                    : providerMeta.acceptingBookings
                      ? 'Đang mở nhận đơn'
                      : 'Đang tạm đóng'}
              </span>
            </div>
          </div>

          {acceptingError && (
            <div className="error-alert" style={{ marginTop: '12px', marginBottom: 0 }}>
              <div className="error-alert-icon">
                <Icons.AlertCircle size={18} />
              </div>
              <div className="error-alert-content">{acceptingError}</div>
              <button
                type="button"
                className="error-alert-retry"
                onClick={handleToggleAcceptingBookings}
                disabled={acceptingBusy}
              >
                <Icons.Refresh size={14} /> Thử lại
              </button>
            </div>
          )}
        </section>
      )}

      {error && <ErrorState error={error} retry={() => loadAll(true)} />}

      {successMsg && (
        <div className="success-alert" role="status">
          <Icons.CheckCircle size={18} />
          <span>{successMsg}</span>
        </div>
      )}

      {loading ? (
        <Loading message="Đang tải lịch làm việc hằng tuần..." />
      ) : isShop ? (
        activeStaff.length === 0 && shifts.length === 0 ? (
          <section className="panel">
            <Empty
              icon={<Icons.Staff size={40} />}
              title="Cơ sở chưa có nhân viên đang hoạt động"
              note="Hãy thêm ít nhất một nhân viên đang hoạt động trước khi thiết lập lịch làm việc lặp hằng tuần."
              action={
                onOpenStaff && (
                  <button
                    type="button"
                    className="btn-primary"
                    onClick={onOpenStaff}
                  >
                    <Icons.Staff size={16} />
                    <span>Mở quản lý Nhân viên</span>
                  </button>
                )
              }
            />
          </section>
        ) : (
          <>
            {/* Staff Filter Bar */}
            <section className="panel filter-panel">
              <div className="weekly-staff-filter-bar">
                <span className="filter-label">Nhân viên:</span>
                <div className="filter-pills">
                  <button
                    type="button"
                    className={`filter-pill ${selectedStaffFilter === 'ALL' ? 'active' : ''}`}
                    onClick={() => setSelectedStaffFilter('ALL')}
                  >
                    Tất cả ({activeStaff.length})
                  </button>
                  {activeStaff.map(member => {
                    const count = shifts.filter(
                      s => String(s.staffId) === String(member.id) && s.active
                    ).length
                    return (
                      <button
                        key={member.id}
                        type="button"
                        className={`filter-pill ${String(selectedStaffFilter) === String(member.id) ? 'active' : ''}`}
                        onClick={() => setSelectedStaffFilter(String(member.id))}
                      >
                        {member.fullName} ({count} ca)
                      </button>
                    )
                  })}
                </div>
              </div>
            </section>

            {/* Weekly Schedule Cards per Staff Member */}
            <div className="weekly-staff-sections">
              {displayedStaffMembers.map(member => {
                const memberShifts = shifts.filter(
                  s => String(s.staffId) === String(member.id)
                )
                const byDay = new Map()
                ISO_WEEKDAYS.forEach(d => byDay.set(d.value, []))
                memberShifts.forEach(s => {
                  if (!byDay.has(s.weekday)) byDay.set(s.weekday, [])
                  byDay.get(s.weekday).push(s)
                })
                const activeCount = memberShifts.filter(s => s.active).length

                return (
                  <section key={member.id} className="panel weekly-staff-panel">
                    <div className="weekly-staff-panel-header">
                      <div className="weekly-staff-identity">
                        <div className="staff-avatar-circle">
                          {member.fullName.slice(0, 1).toUpperCase()}
                        </div>
                        <div>
                          <div className="weekly-staff-title-row">
                            <h3 className="panel-title">{member.fullName}</h3>
                            {!member.active && (
                              <span className="badge badge-warning">
                                Đã ngừng hoạt động
                              </span>
                            )}
                            <span className="badge badge-primary">
                              {activeCount} ca đang bật / tuần
                            </span>
                          </div>
                          <p className="panel-subtitle">
                            {member.skills
                              ? `Mô tả chuyên môn: ${member.skills}`
                              : 'Chưa nhập mô tả kỹ năng tham khảo'}
                          </p>
                        </div>
                      </div>

                      {member.active && (
                        <button
                          type="button"
                          className="btn-secondary btn-sm"
                          onClick={() =>
                            openAddModal({ staffId: member.id, weekday: 1 })
                          }
                        >
                          <Icons.Plus size={14} />
                          <span>Thêm ca cho {member.fullName}</span>
                        </button>
                      )}
                    </div>

                    {renderDayRows(byDay, member.active ? member.id : '')}
                  </section>
                )
              })}
            </div>

            {/* Distinct Read-Only Legacy Date Schedules Archive (if any exist in DB) */}
            {legacySchedules.length > 0 && (
              <section className="panel legacy-schedules-panel">
                <div className="legacy-schedules-header">
                  <div>
                    <h4 className="panel-title">
                      Ca theo ngày cụ thể trước đây ({legacySchedules.length} bản ghi lưu trữ)
                    </h4>
                    <p className="panel-subtitle">
                      Chỉ hiển thị để đối chiếu lịch sử — hệ thống không tự chuyển thành lịch tuần và không dùng để tính giờ trống mới.
                    </p>
                  </div>
                  <button
                    type="button"
                    className="btn-secondary btn-sm"
                    onClick={() => setShowLegacy(v => !v)}
                  >
                    <span>{showLegacy ? 'Thu gọn' : 'Xem ca cũ'}</span>
                  </button>
                </div>

                {showLegacy && (
                  <div className="table-responsive" style={{ marginTop: '12px' }}>
                    <table className="data-table">
                      <thead>
                        <tr>
                          <th>Mã cũ</th>
                          <th>Nhân viên</th>
                          <th>Bắt đầu</th>
                          <th>Kết thúc</th>
                          <th>Trạng thái cũ</th>
                          <th>Ghi chú</th>
                        </tr>
                      </thead>
                      <tbody>
                        {legacySchedules.map(item => (
                          <tr key={item.id}>
                            <td className="cell-nowrap">#{item.id}</td>
                            <td className="cell-nowrap">
                              {resolveScheduleStaffLabel(item, staffList)}
                            </td>
                            <td className="cell-nowrap">
                              {dateTime(item.start_at || item.startAt)}
                            </td>
                            <td className="cell-nowrap">
                              {dateTime(item.end_at || item.endAt)}
                            </td>
                            <td className="cell-nowrap">
                              <Status value={item.status || 'AVAILABLE'} />
                            </td>
                            <td>{item.note || '—'}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>
            )}
          </>
        )
      ) : (
        /* INDIVIDUAL Weekly Schedule */
        <section className="panel weekly-staff-panel">
          <div className="weekly-staff-panel-header">
            <div>
              <h3 className="panel-title">Khung giờ rảnh lặp lại mỗi tuần</h3>
              <p className="panel-subtitle">
                Bạn có thể thêm nhiều khoảng giờ không chồng lấn trong cùng một ngày (ví dụ 08:00–12:00 và 13:30–17:30).
              </p>
            </div>
            <button
              type="button"
              className="btn-secondary btn-sm"
              onClick={() => openAddModal({ weekday: 1 })}
            >
              <Icons.Plus size={14} />
              <span>Thêm khung giờ</span>
            </button>
          </div>
          {renderDayRows(individualByDay, '')}
        </section>
      )}

      {/* Add / Edit Weekly Shift Modal */}
      {editing && (
        <Modal
          title={
            editing.id
              ? 'Chỉnh sửa khung giờ hằng tuần'
              : isShop
                ? 'Thêm ca làm việc hằng tuần'
                : 'Thêm khung giờ nhận khách hằng tuần'
          }
          subtitle="Lịch sẽ tự động lặp lại mỗi tuần theo thứ đã chọn (Asia/Ho_Chi_Minh)"
          onClose={closeModal}
          maxWidth={520}
        >
          <form onSubmit={handleSaveShift} className="modal-form">
            {modalError && (
              <div className="error-alert modal-inline-alert" role="alert">
                <div className="error-alert-icon">
                  <Icons.AlertCircle size={18} />
                </div>
                <div className="error-alert-content">{modalError}</div>
              </div>
            )}

            <div className="form-grid">
              {isShop && (
                <div className="form-group form-full">
                  <label className="form-label" htmlFor="weekly-staff-select">
                    Nhân viên đang hoạt động <span className="req-mark">*</span>
                  </label>
                  <select
                    id="weekly-staff-select"
                    className="form-select"
                    value={formValues.staffId || ''}
                    onChange={e => updateField('staffId', e.target.value)}
                    required
                  >
                    <option value="" disabled>
                      -- Chọn nhân viên --
                    </option>
                    {currentEditStaffMissing && formValues.staffId && (
                      <option value={formValues.staffId} disabled>
                        {matchedInactiveStaff
                          ? `${matchedInactiveStaff.fullName} (đã ngừng hoạt động — hãy chọn nhân viên khác)`
                          : `Nhân viên #${formValues.staffId}`}
                      </option>
                    )}
                    {activeStaff.map(member => (
                      <option key={member.id} value={member.id}>
                        {member.fullName}
                        {member.skills ? ` — ${member.skills}` : ''}
                      </option>
                    ))}
                  </select>
                </div>
              )}

              <div className="form-group form-full">
                <label className="form-label" htmlFor="weekly-weekday-select">
                  Thứ trong tuần <span className="req-mark">*</span>
                </label>
                <select
                  id="weekly-weekday-select"
                  className="form-select"
                  value={formValues.weekday || '1'}
                  onChange={e => updateField('weekday', e.target.value)}
                  required
                >
                  {ISO_WEEKDAYS.map(day => (
                    <option key={day.value} value={day.value}>
                      {day.label}
                    </option>
                  ))}
                </select>
              </div>

              <div className="form-group">
                <label className="form-label" htmlFor="weekly-start-input">
                  Giờ bắt đầu <span className="req-mark">*</span>
                </label>
                <input
                  id="weekly-start-input"
                  type="time"
                  step="60"
                  className="form-input"
                  value={formValues.startTime || ''}
                  onChange={e => updateField('startTime', e.target.value)}
                  required
                />
              </div>

              <div className="form-group">
                <label className="form-label" htmlFor="weekly-end-input">
                  Giờ kết thúc <span className="req-mark">*</span>
                </label>
                <input
                  id="weekly-end-input"
                  type="time"
                  step="60"
                  className="form-input"
                  value={formValues.endTime || ''}
                  onChange={e => updateField('endTime', e.target.value)}
                  required
                />
              </div>

              <div className="form-group form-full">
                <label className="weekly-checkbox-row" htmlFor="weekly-active-checkbox">
                  <input
                    id="weekly-active-checkbox"
                    type="checkbox"
                    checked={Boolean(formValues.active)}
                    onChange={e => updateField('active', e.target.checked)}
                  />
                  <div>
                    <strong>Kích hoạt nhận lịch cho khung giờ này</strong>
                    <span>
                      Bỏ chọn nếu muốn lưu sẵn khung giờ nhưng tạm thời chưa mở cho khách đặt.
                    </span>
                  </div>
                </label>
              </div>
            </div>

            <p className="field-helper-note" style={{ marginTop: '4px' }}>
              Có thể tạo nhiều khoảng giờ trong cùng một ngày (ví dụ 08:00–12:00 và 13:00–17:00) miễn là các ca đang bật không chồng lấn nhau.
            </p>

            <div className="modal-actions-footer">
              <button
                type="button"
                className="btn-secondary"
                onClick={closeModal}
                disabled={submitting}
              >
                Hủy bỏ
              </button>
              <button
                type="submit"
                className="btn-primary"
                disabled={submitting || (isShop && activeStaff.length === 0)}
              >
                <Icons.Check size={16} />
                <span>{submitting ? 'Đang lưu…' : 'Lưu khung giờ'}</span>
              </button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  )
}
