import { rowsOf } from '../../shared/api'

export function isRecordActive(item) {
  if (!item || typeof item !== 'object') return false
  if (item.is_active === 0 || item.is_active === false || item.is_active === '0') return false
  if (item.isActive === 0 || item.isActive === false || item.isActive === '0') return false
  return true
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
