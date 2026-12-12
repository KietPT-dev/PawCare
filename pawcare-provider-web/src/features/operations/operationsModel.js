import { rowsOf } from '../../shared/api'

export const ISO_WEEKDAYS = [
  { value: 1, label: 'Thứ Hai', shortLabel: 'T2' },
  { value: 2, label: 'Thứ Ba', shortLabel: 'T3' },
  { value: 3, label: 'Thứ Tư', shortLabel: 'T4' },
  { value: 4, label: 'Thứ Năm', shortLabel: 'T5' },
  { value: 5, label: 'Thứ Sáu', shortLabel: 'T6' },
  { value: 6, label: 'Thứ Bảy', shortLabel: 'T7' },
  { value: 7, label: 'Chủ Nhật', shortLabel: 'CN' },
]

export function weekdayLabel(weekday) {
  const num = Number(weekday)
  return ISO_WEEKDAYS.find(d => d.value === num)?.label || `Thứ #${weekday}`
}

export function parseBooleanFlag(value, fallback = null) {
  if (value === true || value === 1 || value === '1' || value === 'true') return true
  if (value === false || value === 0 || value === '0' || value === 'false') return false
  return fallback
}

export function isRecordActive(item) {
  if (!item || typeof item !== 'object') return false
  if (item.is_active === 0 || item.is_active === false || item.is_active === '0') return false
  if (item.isActive === 0 || item.isActive === false || item.isActive === '0') return false
  if (item.active === 0 || item.active === false || item.active === '0') return false
  return true
}

export function resolveProviderProfileMeta(provider) {
  if (!provider || typeof provider !== 'object') {
    return {
      loaded: false,
      id: null,
      name: '',
      providerType: '',
      status: '',
      isActive: null,
      acceptingBookings: null,
    }
  }
  const rawType = String(provider.provider_type ?? provider.providerType ?? '').trim().toUpperCase()
  const rawStatus = String(provider.status ?? '').trim().toUpperCase()
  const rawAccepting = provider.accepting_bookings ?? provider.acceptingBookings
  return {
    loaded: true,
    id: provider.id ?? null,
    name: String(provider.name ?? provider.business_name ?? '').trim(),
    providerType: rawType === 'INDIVIDUAL' ? 'INDIVIDUAL' : rawType === 'SHOP' ? 'SHOP' : rawType,
    status: rawStatus,
    isActive: parseBooleanFlag(provider.is_active ?? provider.isActive, true),
    acceptingBookings: parseBooleanFlag(rawAccepting, null),
  }
}

export function normalizeTimeHHmm(value) {
  if (value === null || value === undefined) return ''
  const raw = String(value).trim()
  const match = raw.match(/^(\d{1,2}):(\d{2})(?::(\d{2}))?$/)
  if (!match) return raw.slice(0, 5)
  const hh = match[1].padStart(2, '0')
  const mm = match[2]
  return `${hh}:${mm}`
}

export function normalizeApiTimeString(value) {
  if (value === null || value === undefined) return ''
  const raw = String(value).trim()
  const match = raw.match(/^(\d{1,2}):(\d{2})(?::(\d{2}))?$/)
  if (!match) return raw
  const hh = match[1].padStart(2, '0')
  const mm = match[2]
  const ss = match[3]
  return ss && ss !== '00' ? `${hh}:${mm}:${ss}` : `${hh}:${mm}`
}

export function timeToSeconds(value) {
  if (!value) return null
  const match = String(value).trim().match(/^(\d{1,2}):(\d{2})(?::(\d{2}))?$/)
  if (!match) return null
  const hh = Number(match[1])
  const mm = Number(match[2])
  const ss = match[3] ? Number(match[3]) : 0
  if (hh < 0 || hh > 23 || mm < 0 || mm > 59 || ss < 0 || ss > 59) return null
  return hh * 3600 + mm * 60 + ss
}

export function normalizeWeeklyShifts(raw) {
  return rowsOf(raw)
    .filter(item => item && item.id !== null && item.id !== undefined)
    .map(item => {
      const rawStaff = item.staff_id ?? item.staffId
      const staffId =
        rawStaff === null || rawStaff === undefined || String(rawStaff).trim() === ''
          ? null
          : Number(rawStaff)
      const startRaw = normalizeApiTimeString(item.start_time ?? item.startTime)
      const endRaw = normalizeApiTimeString(item.end_time ?? item.endTime)
      return {
        id: Number(item.id),
        staffId: Number.isFinite(staffId) ? staffId : null,
        staffKey: Number.isFinite(staffId) ? String(staffId) : '',
        weekday: Number(item.weekday),
        startTime: normalizeTimeHHmm(startRaw),
        endTime: normalizeTimeHHmm(endRaw),
        apiStartTime: startRaw,
        apiEndTime: endRaw,
        active: isRecordActive(item),
      }
    })
    .filter(item => Number.isFinite(item.id) && item.weekday >= 1 && item.weekday <= 7)
    .sort((a, b) => {
      if (a.weekday !== b.weekday) return a.weekday - b.weekday
      const sa = timeToSeconds(a.apiStartTime) ?? 0
      const sb = timeToSeconds(b.apiStartTime) ?? 0
      if (sa !== sb) return sa - sb
      return a.id - b.id
    })
}

export function buildWeeklyShiftFormValues(item = {}, { isShop = true, defaultStaffId = '', defaultWeekday = 1 } = {}) {
  const rawStaff = item?.staffId ?? item?.staff_id ?? defaultStaffId
  const rawWeekday = item?.weekday ?? defaultWeekday ?? 1
  const rawStart = item?.startTime ?? item?.start_time ?? '08:00'
  const rawEnd = item?.endTime ?? item?.end_time ?? '12:00'
  const active = item && Object.keys(item).length > 0 && ('active' in item || 'is_active' in item || 'isActive' in item)
    ? isRecordActive(item)
    : true

  return {
    staffId: isShop && rawStaff !== null && rawStaff !== undefined ? String(rawStaff).trim() : '',
    weekday: String(rawWeekday || 1),
    startTime: normalizeTimeHHmm(rawStart) || '08:00',
    endTime: normalizeTimeHHmm(rawEnd) || '12:00',
    active,
  }
}

export function validateWeeklyShiftForm(
  formValues,
  { isShop = true, existingShifts = [], editingId = null } = {}
) {
  const weekdayNum = Number(formValues?.weekday)
  if (!Number.isInteger(weekdayNum) || weekdayNum < 1 || weekdayNum > 7) {
    return { error: 'Vui lòng chọn thứ trong tuần hợp lệ (Thứ Hai đến Chủ Nhật).' }
  }

  let staffIdValue = null
  if (isShop) {
    const parsedStaff = Number(formValues?.staffId)
    if (!formValues?.staffId || !Number.isFinite(parsedStaff) || parsedStaff <= 0) {
      return { error: 'Vui lòng chọn nhân viên đang hoạt động phụ trách lịch này.' }
    }
    staffIdValue = parsedStaff
  }

  const startStr = normalizeApiTimeString(formValues?.startTime)
  const endStr = normalizeApiTimeString(formValues?.endTime)
  const startSec = timeToSeconds(startStr)
  const endSec = timeToSeconds(endStr)

  if (startSec === null || endSec === null) {
    return { error: 'Vui lòng nhập giờ bắt đầu và giờ kết thúc hợp lệ theo định dạng HH:mm.' }
  }
  if (endSec <= startSec) {
    return { error: 'Giờ kết thúc phải sau giờ bắt đầu trong cùng một ngày (không qua nửa đêm).' }
  }

  const active = formValues?.active !== false && formValues?.active !== 'false'
  if (active && Array.isArray(existingShifts)) {
    const editNum = editingId !== null && editingId !== undefined ? Number(editingId) : null
    const conflict = existingShifts.find(s => {
      if (!s.active) return false
      if (editNum !== null && Number(s.id) === editNum) return false
      if (Number(s.weekday) !== weekdayNum) return false
      const sameStaff = isShop ? Number(s.staffId) === staffIdValue : s.staffId === null
      if (!sameStaff) return false
      const sStart = timeToSeconds(s.apiStartTime || s.startTime)
      const sEnd = timeToSeconds(s.apiEndTime || s.endTime)
      if (sStart === null || sEnd === null) return false
      return sStart < endSec && sEnd > startSec
    })
    if (conflict) {
      return {
        error: `Khung giờ ${normalizeTimeHHmm(startStr)}–${normalizeTimeHHmm(endStr)} bị chồng lấn với ca ${conflict.startTime}–${conflict.endTime} đang bật vào ${weekdayLabel(weekdayNum)}.`,
      }
    }
  }

  return {
    error: '',
    payload: {
      staffId: staffIdValue,
      weekday: weekdayNum,
      startTime: startStr,
      endTime: endStr,
      active,
    },
  }
}

export function translateWeeklyApiError(err, fallback = 'Không thể lưu lịch làm việc. Vui lòng thử lại.') {
  const raw = String(err?.message || '').trim()
  const lower = raw.toLowerCase()
  if (err?.status === 404 || lower.includes('shift not found')) {
    return 'Khoảng lịch này không còn tồn tại hoặc vừa bị thay đổi trên thiết bị khác. Hệ thống đã tải lại dữ liệu mới.'
  }
  if (lower.includes('weekly shifts overlap')) {
    return 'Khung giờ bị chồng lấn với một khoảng lịch đang bật khác trong cùng ngày. Vui lòng điều chỉnh giờ hoặc tải lại.'
  }
  if (lower.includes('endtime must follow starttime')) {
    return 'Giờ kết thúc phải sau giờ bắt đầu trong cùng một ngày.'
  }
  if (lower.includes('invalid time')) {
    return 'Định dạng giờ không hợp lệ. Vui lòng nhập theo dạng HH:mm (ví dụ 08:00).'
  }
  if (lower.includes('invalid staff member')) {
    return 'Nhân viên được chọn không tồn tại hoặc đã ngừng hoạt động. Vui lòng tải lại danh sách nhân viên.'
  }
  if (lower.includes('staff is required for shops')) {
    return 'Cơ sở bắt buộc chọn nhân viên cho từng ca tuần; tài khoản cá nhân không gắn nhân viên.'
  }
  if (lower.includes('staff management requires a shop provider')) {
    return 'Chức năng quản lý nhân viên chỉ dành cho Provider loại Cơ sở (SHOP).'
  }
  if (lower.includes('individual provider required')) {
    return 'Công tắc nhận khách cá nhân chỉ áp dụng cho Provider loại Cá nhân (INDIVIDUAL).'
  }
  return raw || fallback
}

export function normalizeCategories(raw) {
  return rowsOf(raw)
    .filter(item => item && item.id !== null && item.id !== undefined && isRecordActive(item))
    .map(item => ({
      id: String(item.id).trim(),
      numericId: Number(item.id),
      name: String(item.name ?? '').trim(),
      description: item.description ? String(item.description).trim() : '',
    }))
    .filter(item => item.id !== '' && item.name !== '')
}

export function normalizeStaffList(raw) {
  return rowsOf(raw)
    .filter(item => item && item.id !== null && item.id !== undefined)
    .map(item => ({
      id: String(item.id).trim(),
      numericId: Number(item.id),
      fullName: String(item.full_name ?? item.fullName ?? '').trim() || `Nhân viên #${item.id}`,
      skills: item.skills ? String(item.skills).trim() : '',
      active: isRecordActive(item),
    }))
    .filter(item => item.id !== '')
}

export function resolveServiceCategoryLabel(service, categories = []) {
  if (!service || typeof service !== 'object') {
    return 'Chưa phân loại'
  }

  const directName = String(service.category_name ?? service.categoryName ?? '').trim()
  if (directName) {
    return directName
  }

  const rawId = service.category_id ?? service.categoryId
  if (rawId === null || rawId === undefined || String(rawId).trim() === '') {
    return 'Chưa phân loại'
  }

  const idStr = String(rawId).trim()
  const matched = Array.isArray(categories)
    ? categories.find(cat => String(cat?.id) === idStr)
    : null

  if (matched?.name) {
    return matched.name
  }

  return `Danh mục #${idStr}`
}

export function resolveScheduleStaffLabel(schedule, staffList = []) {
  if (!schedule || typeof schedule !== 'object') {
    return 'Chưa phân công'
  }

  const directName = String(schedule.staff_name ?? schedule.staffName ?? '').trim()
  if (directName) {
    return directName
  }

  const rawId = schedule.staff_id ?? schedule.staffId
  if (rawId === null || rawId === undefined || String(rawId).trim() === '') {
    return 'Chưa phân công'
  }

  const idStr = String(rawId).trim()
  const matched = Array.isArray(staffList)
    ? staffList.find(member => String(member?.id) === idStr)
    : null

  if (matched?.fullName) {
    return matched.fullName
  }

  return `Nhân viên #${idStr}`
}

export function buildServiceFormValues(item = {}) {
  const rawCategoryId = item?.category_id ?? item?.categoryId
  const rawDuration = item?.duration_minutes ?? item?.durationMinutes
  const rawPetType = item?.pet_type_supported ?? item?.petTypeSupported

  return {
    categoryId:
      rawCategoryId === null || rawCategoryId === undefined
        ? ''
        : String(rawCategoryId).trim(),
    name: String(item?.name ?? ''),
    price:
      item?.price === null || item?.price === undefined ? '' : String(item.price),
    durationMinutes:
      rawDuration === null || rawDuration === undefined
        ? ''
        : String(rawDuration),
    petTypeSupported: rawPetType ? String(rawPetType) : '',
    description: item?.description ? String(item.description) : '',
  }
}

export function buildScheduleFormValues(item = {}) {
  const rawStaffId = item?.staff_id ?? item?.staffId
  const formatDateTimeLocal = val =>
    val ? String(val).replace(' ', 'T').slice(0, 16) : ''

  return {
    staffId:
      rawStaffId === null || rawStaffId === undefined
        ? ''
        : String(rawStaffId).trim(),
    startAt: formatDateTimeLocal(item?.start_at ?? item?.startAt),
    endAt: formatDateTimeLocal(item?.end_at ?? item?.endAt),
    status: String(item?.status || 'AVAILABLE'),
    note: item?.note ? String(item.note) : '',
  }
}

export function buildStaffFormValues(item = {}) {
  return {
    fullName: String(item?.full_name ?? item?.fullName ?? ''),
    phone: item?.phone ? String(item.phone) : '',
    email: item?.email ? String(item.email) : '',
    skills: item?.skills ? String(item.skills) : '',
  }
}
