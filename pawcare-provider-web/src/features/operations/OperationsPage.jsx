import { useEffect, useState, useMemo, useCallback } from 'react'
import { api, rowsOf } from '../../shared/api'
import { money, dateTime } from '../../shared/format'
import { Empty, ErrorState, Loading, Status, Modal } from '../../shared/ui'
import { Icons } from '../../shared/icons'
import WeeklyAvailabilityPanel from './WeeklyAvailabilityPanel'
import {
  buildScheduleFormValues,
  buildServiceFormValues,
  buildStaffFormValues,
  isRecordActive,
  normalizeCategories,
  normalizeStaffList,
  resolveProviderProfileMeta,
  resolveScheduleStaffLabel,
  resolveServiceCategoryLabel,
} from './operationsModel'

const CONFIGS = {
  services: {
    title: 'Dịch vụ & Bảng giá',
    subtitle: 'Quản lý bảng giá, danh mục, thời lượng chăm sóc và loại thú cưng hỗ trợ của cơ sở.',
    icon: Icons.Services,
    path: '/provider/services',
    addLabel: 'Thêm dịch vụ mới',
    unitLabel: 'dịch vụ',
  },
  staff: {
    title: 'Đội ngũ nhân viên',
    subtitle: 'Quản lý thông tin kỹ thuật viên, bác sĩ thú y và chuyên viên spa.',
    icon: Icons.Staff,
    path: '/provider/staff',
    addLabel: 'Thêm nhân viên mới',
    unitLabel: 'nhân sự',
  },
  schedules: {
    title: 'Lịch làm việc & Ca trực',
    subtitle: 'Sắp xếp thời gian làm việc của nhân viên và khung giờ nhận booking.',
    icon: Icons.Schedules,
    path: '/provider/schedules',
    addLabel: 'Tạo ca làm việc',
    unitLabel: 'ca trực',
  },
}

const SCHEDULE_STATUS_OPTIONS = [
  { value: 'AVAILABLE', label: 'AVAILABLE — Sẵn sàng nhận lịch' },
  { value: 'BOOKED', label: 'BOOKED — Đã có khách đặt' },
  { value: 'BLOCKED', label: 'BLOCKED — Tạm khóa ca' },
]

export default function OperationsPage({
  kind,
  token,
  providerProfile = null,
  onProviderUpdated,
  onNavigate,
}) {
  const providerMeta = useMemo(
    () => resolveProviderProfileMeta(providerProfile),
    [providerProfile]
  )
  const isIndividual = providerMeta.providerType === 'INDIVIDUAL'

  if (kind === 'availability') {
    return (
      <WeeklyAvailabilityPanel
        mode="individual"
        token={token}
        providerProfile={providerProfile}
        onProviderUpdated={onProviderUpdated}
      />
    )
  }

  if (isIndividual && (kind === 'staff' || kind === 'schedules')) {
    return (
      <div className="operations-page-container">
        <section className="panel">
          <Empty
            icon={<Icons.Schedules size={40} />}
            title="Mục này dành riêng cho Provider loại Cơ sở (SHOP)"
            note="Tài khoản cá nhân không quản lý danh sách nhân viên riêng. Bạn có thể thiết lập khung giờ rảnh lặp hằng tuần và bật/tắt nhận khách tại mục Lịch nhận khách."
            action={
              onNavigate && (
                <button
                  type="button"
                  className="btn-primary"
                  onClick={() => onNavigate('availability')}
                >
                  <Icons.Schedules size={16} />
                  <span>Mở Lịch nhận khách</span>
                </button>
              )
            }
          />
        </section>
      </div>
    )
  }

  if (kind === 'schedules') {
    return (
      <WeeklyAvailabilityPanel
        mode="shop"
        token={token}
        providerProfile={providerProfile}
        onProviderUpdated={onProviderUpdated}
        onOpenStaff={onNavigate ? () => onNavigate('staff') : undefined}
      />
    )
  }

  const c = CONFIGS[kind] || CONFIGS.services
  const IconComponent = c.icon

  const [rows, setRows] = useState([])
  const [loading, setLoading] = useState(true)
  const [refreshing, setRefreshing] = useState(false)
  const [error, setError] = useState('')
  const [modalError, setModalError] = useState('')
  const [successMsg, setSuccessMsg] = useState('')
  const [editing, setEditing] = useState(null)
  const [formValues, setFormValues] = useState({})
  const [search, setSearch] = useState('')
  const [submitting, setSubmitting] = useState(false)

  // Service categories from GET /api/v1/categories (managed by Admin)
  const [categories, setCategories] = useState([])
  const [categoriesLoading, setCategoriesLoading] = useState(false)
  const [categoriesError, setCategoriesError] = useState('')

  // Provider staff from GET /api/v1/provider/staff (for schedule staff selector)
  const [staffOptions, setStaffOptions] = useState([])
  const [staffLoading, setStaffLoading] = useState(false)
  const [staffError, setStaffError] = useState('')

  const loadCategories = useCallback(async () => {
    setCategoriesLoading(true)
    try {
      const res = await api('/categories', {}, token)
      setCategories(normalizeCategories(res))
      setCategoriesError('')
    } catch (e) {
      setCategoriesError(e.message || 'Không thể tải danh sách danh mục dịch vụ.')
    } finally {
      setCategoriesLoading(false)
    }
  }, [token])

  const loadStaffOptions = useCallback(async () => {
    if (!token) return
    setStaffLoading(true)
    try {
      const res = await api('/provider/staff', {}, token)
      setStaffOptions(normalizeStaffList(res))
      setStaffError('')
    } catch (e) {
      setStaffError(e.message || 'Không thể tải danh sách nhân viên.')
    } finally {
      setStaffLoading(false)
    }
  }, [token])

  const load = useCallback(
    async (isManual = false) => {
      if (isManual) setRefreshing(true)
      else setLoading(true)

      try {
        const tasks = [api(c.path, {}, token)]
        if (kind === 'services') {
          tasks.push(loadCategories())
        } else if (kind === 'schedules') {
          tasks.push(loadStaffOptions())
        }

        const [mainRes] = await Promise.all(tasks)
        const rawRows = rowsOf(mainRes)
        const visibleRows =
          kind === 'services' || kind === 'staff'
            ? rawRows.filter(isRecordActive)
            : rawRows

        setRows(visibleRows)
        setError('')
      } catch (e) {
        setError(e.message)
      } finally {
        setLoading(false)
        setRefreshing(false)
      }
    },
    [c.path, kind, token, loadCategories, loadStaffOptions]
  )

  useEffect(() => {
    setSearch('')
    setEditing(null)
    setModalError('')
    setSuccessMsg('')
    load()
  }, [kind, token, load])

  const openEditor = item => {
    const target = item || {}
    setModalError('')
    if (kind === 'services') {
      setFormValues(buildServiceFormValues(target))
      if (categoriesError || (!categoriesLoading && categories.length === 0)) {
        loadCategories()
      }
    } else if (kind === 'schedules') {
      setFormValues(buildScheduleFormValues(target))
      if (staffError || (!staffLoading && staffOptions.length === 0)) {
        loadStaffOptions()
      }
    } else {
      setFormValues(buildStaffFormValues(target))
    }
    setEditing(target)
  }

  const closeEditor = () => {
    if (submitting) return
    setEditing(null)
    setModalError('')
  }

  const updateField = (key, value) => {
    setFormValues(prev => ({ ...prev, [key]: value }))
    if (modalError) setModalError('')
  }

  const activeStaffOptions = useMemo(
    () => staffOptions.filter(s => s.active),
    [staffOptions]
  )

  const filteredRows = useMemo(() => {
    if (!search.trim()) return rows
    const q = search.trim().toLowerCase()
    return rows.filter(r => {
      const extraLabel =
        kind === 'services'
          ? resolveServiceCategoryLabel(r, categories)
          : kind === 'schedules'
            ? resolveScheduleStaffLabel(r, staffOptions)
            : ''
      return `${Object.values(r).join(' ')} ${extraLabel}`
        .toLowerCase()
        .includes(q)
    })
  }, [rows, search, kind, categories, staffOptions])

  async function save(e) {
    e.preventDefault()
    setModalError('')

    let payload = {}

    if (kind === 'services') {
      const categoryIdNum = Number(formValues.categoryId)
      const priceNum = Number(formValues.price)
      const durationNum = Number(formValues.durationMinutes)
      const trimmedName = String(formValues.name || '').trim()

      if (!formValues.categoryId || !Number.isFinite(categoryIdNum) || categoryIdNum <= 0) {
        setModalError('Vui lòng chọn danh mục dịch vụ hợp lệ.')
        return
      }
      if (!trimmedName) {
        setModalError('Vui lòng nhập tên dịch vụ.')
        return
      }
      if (!Number.isFinite(priceNum) || priceNum < 0 || !Number.isFinite(durationNum) || durationNum < 1) {
        setModalError('Đơn giá không được âm và thời lượng phải tối thiểu 1 phút.')
        return
      }

      payload = {
        categoryId: categoryIdNum,
        name: trimmedName,
        price: priceNum,
        durationMinutes: Math.round(durationNum),
        petTypeSupported: String(formValues.petTypeSupported || '').trim(),
        description: String(formValues.description || '').trim(),
      }
    } else if (kind === 'staff') {
      const fullName = String(formValues.fullName || '').trim()
      if (!fullName) {
        setModalError('Vui lòng nhập họ và tên nhân viên.')
        return
      }
      payload = {
        fullName,
        phone: String(formValues.phone || '').trim(),
        email: String(formValues.email || '').trim(),
        skills: String(formValues.skills || '').trim(),
      }
    } else if (kind === 'schedules') {
      const staffIdNum = Number(formValues.staffId)
      if (!formValues.staffId || !Number.isFinite(staffIdNum) || staffIdNum <= 0) {
        setModalError('Vui lòng chọn nhân viên phụ trách ca làm việc.')
        return
      }
      if (!formValues.startAt || !formValues.endAt) {
        setModalError('Vui lòng nhập đầy đủ thời gian bắt đầu và kết thúc.')
        return
      }
      if (new Date(formValues.endAt) <= new Date(formValues.startAt)) {
        setModalError('Thời điểm kết thúc ca phải sau thời điểm bắt đầu.')
        return
      }
      payload = {
        staffId: staffIdNum,
        startAt: formValues.startAt,
        endAt: formValues.endAt,
        status: formValues.status || 'AVAILABLE',
        note: String(formValues.note || '').trim(),
      }
    }

    setSubmitting(true)
    try {
      await api(
        `${c.path}${editing?.id ? '/' + editing.id : ''}`,
        {
          method: editing?.id ? 'PUT' : 'POST',
          body: JSON.stringify(payload),
        },
        token
      )
      setSuccessMsg(
        `${editing?.id ? 'Cập nhật' : 'Thêm mới'} ${c.title.toLowerCase()} thành công!`
      )
      setEditing(null)
      setModalError('')
      setTimeout(() => setSuccessMsg(''), 4000)
      await load(true)
    } catch (e) {
      setModalError(e.message || 'Không thể lưu dữ liệu. Vui lòng thử lại.')
    } finally {
      setSubmitting(false)
    }
  }

  async function remove(id) {
    const confirmText =
      kind === 'staff'
        ? 'Xác nhận ngừng hoạt động nhân viên này? Nhân viên sẽ không còn xuất hiện trong danh sách nhận lịch mới.'
        : 'Xác nhận xóa mục này? Dữ liệu bị xóa sẽ không thể khôi phục.'
    if (!window.confirm(confirmText)) {
      return
    }
    try {
      await api(`${c.path}/${id}`, { method: 'DELETE' }, token)
      setSuccessMsg(
        kind === 'staff'
          ? 'Đã ngừng hoạt động nhân viên đã chọn!'
          : 'Đã xóa thành công mục đã chọn!'
      )
      setTimeout(() => setSuccessMsg(''), 4000)
      await load(true)
    } catch (e) {
      setError(e.message)
    }
  }

  const currentEditCategoryMissing =
    kind === 'services' &&
    Boolean(editing?.id) &&
    Boolean(formValues.categoryId) &&
    categories.length > 0 &&
    !categories.some(cat => cat.id === String(formValues.categoryId))

  const currentEditStaffMissing =
    kind === 'schedules' &&
    Boolean(editing?.id) &&
    Boolean(formValues.staffId) &&
    !activeStaffOptions.some(member => member.id === String(formValues.staffId))

  const matchedInactiveStaff =
    currentEditStaffMissing
      ? staffOptions.find(member => member.id === String(formValues.staffId))
      : null

  const disableModalSubmit =
    submitting ||
    (kind === 'services' &&
      !editing?.id &&
      (categoriesLoading || Boolean(categoriesError) || categories.length === 0)) ||
    (kind === 'schedules' &&
      !editing?.id &&
      (staffLoading || Boolean(staffError) || activeStaffOptions.length === 0))

  return (
    <div className="operations-page-container">
      {/* Header */}
      <header className="page-header">
        <div className="page-header-left">
          <div className="page-title-row">
            <h1 className="page-title">{c.title}</h1>
            <span className="badge badge-neutral">
              {rows.length} {c.unitLabel}
            </span>
          </div>
          <p className="page-subtitle">{c.subtitle}</p>
        </div>
        <div className="page-header-actions">
          <button
            type="button"
            className="btn-secondary"
            onClick={() => load(true)}
            disabled={refreshing || loading}
          >
            <Icons.Refresh size={16} className={refreshing ? 'animate-spin' : ''} />
            <span>{refreshing ? 'Đang làm mới…' : 'Làm mới'}</span>
          </button>
          <button
            type="button"
            className="btn-primary"
            onClick={() => openEditor({})}
          >
            <Icons.Plus size={16} />
            <span>{c.addLabel}</span>
          </button>
        </div>
      </header>

      {error && <ErrorState error={error} retry={() => load(true)} />}
      {kind === 'services' && categoriesError && !loading && (
        <ErrorState
          error={`Không thể đồng bộ danh mục dịch vụ từ hệ thống: ${categoriesError}`}
          retry={loadCategories}
        />
      )}
      {successMsg && (
        <div className="success-alert" role="status">
          <Icons.CheckCircle size={18} />
          <span>{successMsg}</span>
        </div>
      )}

      {/* Toolbar / Search */}
      <section className="panel filter-panel">
        <div className="operations-toolbar-row">
          <div className="search-input-wrapper">
            <Icons.Search size={16} />
            <input
              type="text"
              className="search-input"
              placeholder={`Tìm kiếm trong ${c.title.toLowerCase()}…`}
              value={search}
              onChange={e => setSearch(e.target.value)}
            />
            {search && (
              <button
                type="button"
                className="search-clear-btn"
                aria-label="Xóa từ khóa tìm kiếm"
                onClick={() => setSearch('')}
              >
                <Icons.Close size={14} />
              </button>
            )}
          </div>
          {kind === 'services' && !categoriesLoading && categories.length > 0 && (
            <div className="toolbar-meta-pills" aria-label="Danh mục hiện có trên sàn">
              <span className="toolbar-meta-label">Danh mục sàn:</span>
              {categories.slice(0, 5).map(cat => (
                <span key={cat.id} className="badge badge-primary">
                  {cat.name}
                </span>
              ))}
              {categories.length > 5 && (
                <span className="badge badge-neutral">+{categories.length - 5}</span>
              )}
            </div>
          )}
        </div>
      </section>

      {/* Main Content Area */}
      {loading ? (
        <Loading />
      ) : filteredRows.length === 0 ? (
        <section className="panel">
          <Empty
            icon={<IconComponent size={40} />}
            title={`Chưa có ${c.title.toLowerCase()} nào`}
            note={
              search
                ? 'Không tìm thấy kết quả phù hợp với từ khóa tìm kiếm.'
                : `Bắt đầu thêm ${c.title.toLowerCase()} để đưa cơ sở của bạn vào vận hành thực tế.`
            }
            action={
              search ? (
                <button
                  type="button"
                  className="btn-secondary"
                  onClick={() => setSearch('')}
                >
                  <Icons.Refresh size={15} />
                  <span>Xóa tìm kiếm</span>
                </button>
              ) : (
                <button
                  type="button"
                  className="btn-primary"
                  onClick={() => openEditor({})}
                >
                  <Icons.Plus size={16} />
                  <span>{c.addLabel}</span>
                </button>
              )
            }
          />
        </section>
      ) : kind === 'services' ? (
        /* Services Grid Layout */
        <div className="service-cards-grid">
          {filteredRows.map(x => {
            const categoryLabel = resolveServiceCategoryLabel(x, categories)
            return (
              <article key={x.id} className="service-card">
                <div className="service-card-header">
                  <div className="service-icon-box">
                    <Icons.Paw size={22} />
                  </div>
                  <div className="service-header-meta">
                    <span className="service-category-pill" title={categoryLabel}>
                      {categoryLabel}
                    </span>
                    <strong className="service-title-text">{x.name}</strong>
                  </div>
                </div>

                <p className="service-desc-text">
                  {x.description || 'Chưa có mô tả chi tiết cho dịch vụ này.'}
                </p>

                <div className="service-specs-row">
                  <div className="spec-item">
                    <Icons.Clock size={14} />
                    <span>{x.duration_minutes ?? x.durationMinutes ?? 60} phút</span>
                  </div>
                  <div className="spec-item">
                    <span>🐾 {x.pet_type_supported || x.petTypeSupported || 'Tất cả thú cưng'}</span>
                  </div>
                </div>

                <div className="service-card-footer">
                  <div className="service-price-block">
                    <span className="price-label">Đơn giá niêm yết</span>
                    <strong className="price-amount text-emerald">
                      {money(x.price)}
                    </strong>
                  </div>
                  <div className="card-actions-group">
                    <button
                      type="button"
                      className="btn-secondary btn-sm"
                      onClick={() => openEditor(x)}
                      title="Chỉnh sửa dịch vụ"
                    >
                      <Icons.Edit size={14} />
                      <span>Sửa</span>
                    </button>
                    <button
                      type="button"
                      className="btn-ghost-danger btn-sm"
                      onClick={() => remove(x.id)}
                      title="Xóa dịch vụ"
                      aria-label={`Xóa dịch vụ ${x.name || ''}`}
                    >
                      <Icons.Trash size={14} />
                      <span>Xóa</span>
                    </button>
                  </div>
                </div>
              </article>
            )
          })}
        </div>
      ) : kind === 'staff' ? (
        /* Staff Grid Layout */
        <div className="staff-cards-grid">
          {filteredRows.map(x => {
            const displayName = x.full_name || x.fullName || 'Nhân viên'
            const skillList = String(x.skills || '')
              .split(',')
              .map(s => s.trim())
              .filter(Boolean)

            return (
              <article key={x.id} className="staff-card">
                <div className="staff-card-header">
                  <div className="staff-avatar-circle">
                    {displayName.slice(0, 1).toUpperCase()}
                  </div>
                  <div className="staff-meta">
                    <strong className="staff-name-title">{displayName}</strong>
                    <span className="staff-role-pill">Kỹ thuật viên · #{x.id}</span>
                  </div>
                </div>

                <div className="staff-contacts">
                  <div className="contact-item">
                    <Icons.User size={14} className="text-muted" />
                    <span className="contact-text-truncate">
                      {x.email || 'Chưa cập nhật email'}
                    </span>
                  </div>
                  <div className="contact-item">
                    <Icons.Clock size={14} className="text-muted" />
                    <span>{x.phone || 'Chưa cập nhật số điện thoại'}</span>
                  </div>
                </div>

                <div className="staff-skills-box">
                  <span className="skills-label">Mô tả kỹ năng (tham khảo):</span>
                  <div className="skills-tags">
                    {(skillList.length > 0 ? skillList : ['Chưa nhập mô tả kỹ năng']).map(
                      (s, idx) => (
                        <span key={idx} className="skill-tag">
                          {s}
                        </span>
                      )
                    )}
                  </div>
                </div>

                <div className="staff-card-footer">
                  <button
                    type="button"
                    className="btn-secondary btn-sm"
                    onClick={() => openEditor(x)}
                  >
                    <Icons.Edit size={14} />
                    <span>Sửa thông tin</span>
                  </button>
                  <button
                    type="button"
                    className="btn-ghost-danger btn-sm"
                    onClick={() => remove(x.id)}
                    title="Ngừng hoạt động nhân viên"
                    aria-label={`Ngừng hoạt động nhân viên ${displayName}`}
                  >
                    <Icons.Trash size={14} />
                    <span>Ngừng hoạt động</span>
                  </button>
                </div>
              </article>
            )
          })}
        </div>
      ) : (
        /* Schedules Table Layout */
        <section className="panel">
          <div className="table-responsive">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Mã ca trực</th>
                  <th>Nhân viên phụ trách</th>
                  <th>Thời gian bắt đầu</th>
                  <th>Thời gian kết thúc</th>
                  <th style={{ textAlign: 'center' }}>Trạng thái ca</th>
                  <th>Ghi chú</th>
                  <th style={{ textAlign: 'right' }}>Thao tác</th>
                </tr>
              </thead>
              <tbody>
                {filteredRows.map(x => (
                  <tr key={x.id}>
                    <td className="cell-nowrap">
                      <span className="badge badge-neutral">Ca #{x.id}</span>
                    </td>
                    <td className="cell-nowrap">
                      <div className="schedule-staff-cell">
                        <Icons.User size={15} className="text-muted" />
                        <strong>{resolveScheduleStaffLabel(x, staffOptions)}</strong>
                      </div>
                    </td>
                    <td className="cell-nowrap">
                      <div className="booking-time-cell">
                        <Icons.Clock size={14} className="text-muted" />
                        <span>{dateTime(x.start_at || x.startAt)}</span>
                      </div>
                    </td>
                    <td className="cell-nowrap">
                      <div className="booking-time-cell">
                        <Icons.Clock size={14} className="text-muted" />
                        <span>{dateTime(x.end_at || x.endAt)}</span>
                      </div>
                    </td>
                    <td className="cell-nowrap" style={{ textAlign: 'center' }}>
                      <Status value={x.status || 'AVAILABLE'} />
                    </td>
                    <td>
                      <span className="schedule-note-text">
                        {x.note || '—'}
                      </span>
                    </td>
                    <td className="cell-nowrap" style={{ textAlign: 'right' }}>
                      <div className="table-actions-group">
                        <button
                          type="button"
                          className="btn-secondary btn-sm"
                          onClick={() => openEditor(x)}
                        >
                          <Icons.Edit size={13} />
                          <span>Sửa</span>
                        </button>
                        <button
                          type="button"
                          className="btn-ghost-danger btn-sm"
                          onClick={() => remove(x.id)}
                          aria-label={`Xóa ca trực #${x.id}`}
                        >
                          <Icons.Trash size={13} />
                          <span>Xóa</span>
                        </button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      )}

      {/* Add / Edit Modal */}
      {editing && (
        <Modal
          title={`${editing.id ? 'Chỉnh sửa' : 'Thêm mới'} ${c.title}`}
          subtitle="Điền đầy đủ thông tin bên dưới để cập nhật hệ thống"
          onClose={closeEditor}
          maxWidth={560}
        >
          <form onSubmit={save} className="modal-form">
            {modalError && (
              <div className="error-alert modal-inline-alert" role="alert">
                <div className="error-alert-icon">
                  <Icons.AlertCircle size={18} />
                </div>
                <div className="error-alert-content">{modalError}</div>
              </div>
            )}

            {kind === 'services' && (
              <div className="form-grid">
                <div className="form-group form-full">
                  <label className="form-label" htmlFor="service-name-input">
                    Tên dịch vụ <span className="req-mark">*</span>
                  </label>
                  <input
                    id="service-name-input"
                    name="name"
                    type="text"
                    className="form-input"
                    placeholder="VD: Cắt tỉa lông toàn diện"
                    value={formValues.name || ''}
                    onChange={e => updateField('name', e.target.value)}
                    required
                  />
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="service-category-select">
                    Danh mục dịch vụ <span className="req-mark">*</span>
                  </label>
                  {categoriesLoading ? (
                    <select
                      id="service-category-select"
                      className="form-select"
                      disabled
                      value=""
                    >
                      <option value="">Đang tải danh mục dịch vụ…</option>
                    </select>
                  ) : categoriesError ? (
                    <>
                      <select
                        id="service-category-select"
                        className="form-select has-error"
                        disabled={!currentEditCategoryMissing}
                        value={formValues.categoryId || ''}
                        onChange={e => updateField('categoryId', e.target.value)}
                      >
                        {currentEditCategoryMissing ? (
                          <option value={formValues.categoryId}>
                            Danh mục hiện tại (#{formValues.categoryId})
                          </option>
                        ) : (
                          <option value="">Không tải được danh mục</option>
                        )}
                      </select>
                      <div className="field-inline-status is-error">
                        <span>Lỗi tải danh mục: {categoriesError}</span>
                        <button
                          type="button"
                          className="btn-text-link"
                          onClick={loadCategories}
                        >
                          Thử lại
                        </button>
                      </div>
                    </>
                  ) : categories.length === 0 ? (
                    <>
                      <select
                        id="service-category-select"
                        className="form-select"
                        disabled={!currentEditCategoryMissing}
                        value={formValues.categoryId || ''}
                        onChange={e => updateField('categoryId', e.target.value)}
                      >
                        {currentEditCategoryMissing ? (
                          <option value={formValues.categoryId}>
                            Danh mục hiện tại (#{formValues.categoryId})
                          </option>
                        ) : (
                          <option value="">Chưa có danh mục hoạt động</option>
                        )}
                      </select>
                      <span className="field-helper-note">
                        Hệ thống chưa có danh mục dịch vụ đang hoạt động do Admin tạo.
                      </span>
                    </>
                  ) : (
                    <>
                      <select
                        id="service-category-select"
                        name="categoryId"
                        className="form-select"
                        value={formValues.categoryId || ''}
                        onChange={e => updateField('categoryId', e.target.value)}
                        required
                      >
                        <option value="" disabled>
                          -- Chọn danh mục dịch vụ --
                        </option>
                        {currentEditCategoryMissing && (
                          <option value={formValues.categoryId}>
                            Danh mục hiện tại (#{formValues.categoryId} — đã tạm ẩn)
                          </option>
                        )}
                        {categories.map(cat => (
                          <option key={cat.id} value={cat.id}>
                            {cat.name}
                          </option>
                        ))}
                      </select>
                      {(() => {
                        const selectedCat = categories.find(
                          cat => cat.id === String(formValues.categoryId)
                        )
                        return selectedCat?.description ? (
                          <span className="field-helper-note">
                            {selectedCat.description}
                          </span>
                        ) : null
                      })()}
                    </>
                  )}
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="service-pet-type-input">
                    Loại thú cưng hỗ trợ
                  </label>
                  <input
                    id="service-pet-type-input"
                    name="petTypeSupported"
                    type="text"
                    className="form-input"
                    placeholder="VD: Chó, Mèo"
                    value={formValues.petTypeSupported || ''}
                    onChange={e => updateField('petTypeSupported', e.target.value)}
                  />
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="service-price-input">
                    Đơn giá (VNĐ) <span className="req-mark">*</span>
                  </label>
                  <input
                    id="service-price-input"
                    name="price"
                    type="number"
                    min="0"
                    step="1000"
                    className="form-input"
                    placeholder="VD: 150000"
                    value={formValues.price ?? ''}
                    onChange={e => updateField('price', e.target.value)}
                    required
                  />
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="service-duration-input">
                    Thời lượng (phút) <span className="req-mark">*</span>
                  </label>
                  <input
                    id="service-duration-input"
                    name="durationMinutes"
                    type="number"
                    min="1"
                    className="form-input"
                    placeholder="VD: 60"
                    value={formValues.durationMinutes ?? ''}
                    onChange={e => updateField('durationMinutes', e.target.value)}
                    required
                  />
                </div>

                <div className="form-group form-full">
                  <label className="form-label" htmlFor="service-desc-input">
                    Mô tả chi tiết
                  </label>
                  <textarea
                    id="service-desc-input"
                    name="description"
                    className="form-textarea"
                    rows="3"
                    placeholder="Mô tả quy trình chăm sóc, sản phẩm sử dụng..."
                    value={formValues.description || ''}
                    onChange={e => updateField('description', e.target.value)}
                  />
                </div>
              </div>
            )}

            {kind === 'staff' && (
              <div className="form-grid">
                <div className="form-group form-full">
                  <label className="form-label" htmlFor="staff-fullname-input">
                    Họ và tên <span className="req-mark">*</span>
                  </label>
                  <input
                    id="staff-fullname-input"
                    name="fullName"
                    type="text"
                    className="form-input"
                    placeholder="VD: Nguyễn Văn A"
                    value={formValues.fullName || ''}
                    onChange={e => updateField('fullName', e.target.value)}
                    required
                  />
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="staff-phone-input">
                    Số điện thoại
                  </label>
                  <input
                    id="staff-phone-input"
                    name="phone"
                    type="tel"
                    className="form-input"
                    placeholder="VD: 0901234567"
                    value={formValues.phone || ''}
                    onChange={e => updateField('phone', e.target.value)}
                  />
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="staff-email-input">
                    Email liên hệ
                  </label>
                  <input
                    id="staff-email-input"
                    name="email"
                    type="email"
                    className="form-input"
                    placeholder="VD: staff@pawcare.vn"
                    value={formValues.email || ''}
                    onChange={e => updateField('email', e.target.value)}
                  />
                </div>

                <div className="form-group form-full">
                  <label className="form-label" htmlFor="staff-skills-input">
                    Mô tả kỹ năng (tham khảo)
                  </label>
                  <input
                    id="staff-skills-input"
                    name="skills"
                    type="text"
                    className="form-input"
                    placeholder="VD: Grooming, Tắm sấy, Chăm sóc mèo"
                    value={formValues.skills || ''}
                    onChange={e => updateField('skills', e.target.value)}
                  />
                  <span className="field-helper-note">
                    Thông tin này dùng để giới thiệu nhân sự khi khách chọn người phụ trách; hệ thống chưa giới hạn nhân viên theo từng dịch vụ riêng biệt.
                  </span>
                </div>
              </div>
            )}

            {kind === 'schedules' && (
              <div className="form-grid">
                <div className="form-group">
                  <label className="form-label" htmlFor="schedule-staff-select">
                    Nhân viên phụ trách <span className="req-mark">*</span>
                  </label>
                  {staffLoading ? (
                    <select
                      id="schedule-staff-select"
                      className="form-select"
                      disabled
                      value=""
                    >
                      <option value="">Đang tải danh sách nhân viên…</option>
                    </select>
                  ) : staffError ? (
                    <>
                      <select
                        id="schedule-staff-select"
                        className="form-select has-error"
                        disabled={!editing?.id}
                        value={formValues.staffId || ''}
                        onChange={e => updateField('staffId', e.target.value)}
                      >
                        {editing?.id && formValues.staffId ? (
                          <option value={formValues.staffId}>
                            Nhân viên hiện tại (#{formValues.staffId})
                          </option>
                        ) : (
                          <option value="">Không tải được nhân viên</option>
                        )}
                      </select>
                      <div className="field-inline-status is-error">
                        <span>{staffError}</span>
                        <button
                          type="button"
                          className="btn-text-link"
                          onClick={loadStaffOptions}
                        >
                          Thử lại
                        </button>
                      </div>
                    </>
                  ) : activeStaffOptions.length === 0 && !editing?.id ? (
                    <>
                      <select
                        id="schedule-staff-select"
                        className="form-select"
                        disabled
                        value=""
                      >
                        <option value="">Chưa có nhân viên hoạt động</option>
                      </select>
                      <span className="field-helper-note">
                        Vui lòng thêm nhân viên ở mục &ldquo;Nhân viên&rdquo; trước khi tạo ca làm việc.
                      </span>
                    </>
                  ) : (
                    <select
                      id="schedule-staff-select"
                      name="staffId"
                      className="form-select"
                      value={formValues.staffId || ''}
                      onChange={e => updateField('staffId', e.target.value)}
                      required
                    >
                      <option value="" disabled>
                        -- Chọn nhân viên --
                      </option>
                      {currentEditStaffMissing && formValues.staffId && (
                        <option value={formValues.staffId}>
                          {matchedInactiveStaff
                            ? `${matchedInactiveStaff.fullName} (ngừng hoạt động)`
                            : `Nhân viên #${formValues.staffId}`}
                        </option>
                      )}
                      {activeStaffOptions.map(member => (
                        <option key={member.id} value={member.id}>
                          {member.fullName}
                          {member.skills ? ` — ${member.skills}` : ''}
                        </option>
                      ))}
                    </select>
                  )}
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="schedule-status-select">
                    Trạng thái ca làm <span className="req-mark">*</span>
                  </label>
                  <select
                    id="schedule-status-select"
                    name="status"
                    className="form-select"
                    value={formValues.status || 'AVAILABLE'}
                    onChange={e => updateField('status', e.target.value)}
                    required
                  >
                    {SCHEDULE_STATUS_OPTIONS.map(opt => (
                      <option key={opt.value} value={opt.value}>
                        {opt.label}
                      </option>
                    ))}
                  </select>
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="schedule-start-input">
                    Thời gian bắt đầu <span className="req-mark">*</span>
                  </label>
                  <input
                    id="schedule-start-input"
                    name="startAt"
                    type="datetime-local"
                    className="form-input"
                    value={formValues.startAt || ''}
                    onChange={e => updateField('startAt', e.target.value)}
                    required
                  />
                </div>

                <div className="form-group">
                  <label className="form-label" htmlFor="schedule-end-input">
                    Thời gian kết thúc <span className="req-mark">*</span>
                  </label>
                  <input
                    id="schedule-end-input"
                    name="endAt"
                    type="datetime-local"
                    className="form-input"
                    value={formValues.endAt || ''}
                    onChange={e => updateField('endAt', e.target.value)}
                    required
                  />
                </div>

                <div className="form-group form-full">
                  <label className="form-label" htmlFor="schedule-note-input">
                    Ghi chú ca trực
                  </label>
                  <input
                    id="schedule-note-input"
                    name="note"
                    type="text"
                    className="form-input"
                    placeholder="VD: Ca sáng thứ 7"
                    value={formValues.note || ''}
                    onChange={e => updateField('note', e.target.value)}
                  />
                </div>
              </div>
            )}

            <div className="modal-actions-footer">
              <button
                type="button"
                className="btn-secondary"
                onClick={closeEditor}
                disabled={submitting}
              >
                Hủy bỏ
              </button>
              <button
                type="submit"
                className="btn-primary"
                disabled={disableModalSubmit}
              >
                <Icons.Check size={16} />
                <span>{submitting ? 'Đang lưu…' : 'Lưu dữ liệu'}</span>
              </button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  )
}
