import { describe, it, expect } from 'vitest'
import fs from 'node:fs'
import path from 'node:path'
import React from 'react'
import { renderToString } from 'react-dom/server'
import { Modal } from '../../shared/ui'
import MessagesPage from '../messages/MessagesPage'
import OperationsPage from './OperationsPage'
import {
  buildScheduleFormValues,
  buildServiceFormValues,
  normalizeCategories,
  normalizeStaffList,
  normalizeWeeklyShifts,
  resolveProviderProfileMeta,
  resolveScheduleStaffLabel,
  resolveServiceCategoryLabel,
  translateWeeklyApiError,
  validateWeeklyShiftForm,
} from './operationsModel'

describe('Operations Category & Staff Model', () => {
  const adminCategories = normalizeCategories([
    { id: 1, name: 'Grooming', description: 'Tắm, sấy và chăm sóc lông', is_active: 1 },
    { id: 2, name: 'Pet Sitting', description: 'Trông giữ thú cưng', is_active: true },
    { id: 3, name: 'Nail Care', description: 'Cắt và chăm sóc móng' },
    { id: 4, name: 'Hidden Category', is_active: 0 },
    { id: null, name: 'Invalid' },
  ])

  it('normalizes only valid active categories from GET /api/v1/categories', () => {
    expect(adminCategories.map(c => ({ id: c.id, name: c.name }))).toEqual([
      { id: '1', name: 'Grooming' },
      { id: '2', name: 'Pet Sitting' },
      { id: '3', name: 'Nail Care' },
    ])
  })

  it('maps service category_id / categoryId to category name and never defaults missing data to #1', () => {
    expect(resolveServiceCategoryLabel({ category_id: 3 }, adminCategories)).toBe('Nail Care')
    expect(resolveServiceCategoryLabel({ categoryId: '2' }, adminCategories)).toBe('Pet Sitting')
    expect(
      resolveServiceCategoryLabel({ category_id: 99, category_name: 'Khám tổng quát' }, adminCategories)
    ).toBe('Khám tổng quát')

    // Missing or null category data must NOT fall back to #1
    expect(resolveServiceCategoryLabel({}, adminCategories)).toBe('Chưa phân loại')
    expect(resolveServiceCategoryLabel({ category_id: null }, adminCategories)).toBe('Chưa phân loại')
    expect(resolveServiceCategoryLabel(null, adminCategories)).toBe('Chưa phân loại')

    // Deactivated or unknown category ID retains explicit ID fallback
    expect(resolveServiceCategoryLabel({ category_id: 4 }, adminCategories)).toBe('Danh mục #4')
  })

  it('populates service & schedule edit forms with existing IDs and datetime-local values', () => {
    const svcForm = buildServiceFormValues({
      id: 10,
      category_id: 2,
      name: 'Trông giữ theo ngày',
      price: 250000,
      duration_minutes: 480,
      pet_type_supported: 'Chó, Mèo',
      description: 'Có camera giám sát',
    })
    expect(svcForm).toEqual({
      categoryId: '2',
      name: 'Trông giữ theo ngày',
      price: '250000',
      durationMinutes: '480',
      petTypeSupported: 'Chó, Mèo',
      description: 'Có camera giám sát',
    })

    const schedForm = buildScheduleFormValues({
      id: 5,
      staff_id: 7,
      start_at: '2026-12-07 08:30:00',
      end_at: '2026-12-07T17:30:00',
      status: 'BOOKED',
      note: 'Ca chính',
    })
    expect(schedForm).toEqual({
      staffId: '7',
      startAt: '2026-12-07T08:30',
      endAt: '2026-12-07T17:30',
      status: 'BOOKED',
      note: 'Ca chính',
    })
  })

  it('normalizes staff list and resolves staff names in schedule rows without #1 fallback', () => {
    const staff = normalizeStaffList([
      { id: 11, full_name: 'Nguyễn Minh Anh', skills: 'Grooming, Spa', is_active: 1 },
      { id: 12, fullName: 'Trần Hoàng Nam', is_active: 0 },
    ])
    expect(staff.filter(s => s.active)).toHaveLength(1)
    expect(resolveScheduleStaffLabel({ staff_id: 11 }, staff)).toBe('Nguyễn Minh Anh')
    expect(resolveScheduleStaffLabel({ staff_id: 12 }, staff)).toBe('Trần Hoàng Nam')
    expect(resolveScheduleStaffLabel({}, staff)).toBe('Chưa phân công')
  })

  it('formats Modal maxWidth safely whether passed number or px string (no "560pxpx" bug)', () => {
    const htmlFromString = renderToString(
      React.createElement(Modal, { title: 'Thêm dịch vụ', maxWidth: '560px' }, 'Body')
    )
    const htmlFromNum = renderToString(
      React.createElement(Modal, { title: 'Thêm dịch vụ', maxWidth: 640 }, 'Body')
    )
    expect(htmlFromString).toContain('max-width:560px')
    expect(htmlFromString).not.toContain('pxpx')
    expect(htmlFromNum).toContain('max-width:640px')
  })

  it('renders OperationsPage (services, staff, SHOP weekly schedules, INDIVIDUAL availability & lock) and MessagesPage cleanly', () => {
    const svcHtml = renderToString(React.createElement(OperationsPage, { kind: 'services', token: 'tok' }))
    const staffHtml = renderToString(React.createElement(OperationsPage, { kind: 'staff', token: 'tok' }))
    const schedHtml = renderToString(
      React.createElement(OperationsPage, {
        kind: 'schedules',
        token: 'tok',
        providerProfile: { id: 1, provider_type: 'SHOP', status: 'APPROVED', accepting_bookings: 1 },
      })
    )
    const indivAvailHtml = renderToString(
      React.createElement(OperationsPage, {
        kind: 'availability',
        token: 'tok',
        providerProfile: { id: 2, provider_type: 'INDIVIDUAL', status: 'APPROVED', accepting_bookings: 0 },
      })
    )
    const indivLockedStaffHtml = renderToString(
      React.createElement(OperationsPage, {
        kind: 'staff',
        token: 'tok',
        providerProfile: { id: 2, provider_type: 'INDIVIDUAL', status: 'APPROVED', accepting_bookings: 1 },
      })
    )
    const msgHtml = renderToString(React.createElement(MessagesPage, { token: 'tok' }))

    expect(svcHtml).toContain('Dịch vụ &amp; Bảng giá')
    expect(svcHtml).toContain('Thêm dịch vụ mới')
    expect(staffHtml).toContain('Đội ngũ nhân viên')
    expect(schedHtml).toContain('Lịch làm việc định kỳ theo tuần')
    expect(schedHtml).toContain('Thêm ca tuần')
    expect(indivAvailHtml).toContain('Lịch nhận khách hằng tuần')
    expect(indivAvailHtml).toContain('Trạng thái nhận đặt lịch')
    expect(indivAvailHtml).toContain('Tạm đóng')
    expect(indivLockedStaffHtml).toContain('Mục này dành riêng cho Provider loại Cơ sở (SHOP)')
    expect(msgHtml).toContain('Tin nhắn khách hàng')
  })

  it('validates weekly recurring shifts: allows multiple non-overlapping intervals per day and blocks overlaps', () => {
    const existing = normalizeWeeklyShifts([
      { id: 1, staff_id: 12, weekday: 1, start_time: '08:00:00', end_time: '12:00:00', is_active: 1 },
      { id: 2, staff_id: 12, weekday: 1, start_time: '12:00:00', end_time: '13:00:00', is_active: 0 },
    ])
    expect(existing).toHaveLength(2)

    // Second interval 13:00-17:00 on Monday for same staff is valid
    const afternoon = validateWeeklyShiftForm(
      { staffId: '12', weekday: '1', startTime: '13:00', endTime: '17:00', active: true },
      { isShop: true, existingShifts: existing }
    )
    expect(afternoon.error).toBe('')
    expect(afternoon.payload).toEqual({
      staffId: 12,
      weekday: 1,
      startTime: '13:00',
      endTime: '17:00',
      active: true,
    })

    // Touching boundary 12:00-13:00 (where inactive shift #2 is disabled) is valid because [08:00,12:00) does not overlap [12:00,13:00)
    const noon = validateWeeklyShiftForm(
      { staffId: '12', weekday: '1', startTime: '12:00', endTime: '13:00', active: true },
      { isShop: true, existingShifts: existing }
    )
    expect(noon.error).toBe('')

    // Overlapping active shift 11:30-14:00 on Monday for staff 12 is blocked
    const overlap = validateWeeklyShiftForm(
      { staffId: '12', weekday: '1', startTime: '11:30', endTime: '14:00', active: true },
      { isShop: true, existingShifts: existing }
    )
    expect(overlap.error).toContain('chồng lấn')

    // Individual provider sends staffId: null
    const indiv = validateWeeklyShiftForm(
      { staffId: '', weekday: '5', startTime: '09:00', endTime: '18:00', active: true },
      { isShop: false, existingShifts: [] }
    )
    expect(indiv.error).toBe('')
    expect(indiv.payload.staffId).toBeNull()

    // Provider profile metadata handles snake_case & camelCase booleans/ints
    expect(resolveProviderProfileMeta({ provider_type: 'INDIVIDUAL', accepting_bookings: 0 }).acceptingBookings).toBe(false)
    expect(resolveProviderProfileMeta({ providerType: 'SHOP', acceptingBookings: true }).acceptingBookings).toBe(true)
    expect(translateWeeklyApiError({ status: 409, message: 'Weekly shifts overlap' })).toContain('chồng lấn')
    expect(translateWeeklyApiError({ status: 404, message: 'Shift not found' })).toContain('thiết bị khác')
  })

  it('defines all CSS variables, button gaps, table scroll wrappers, and viewport breakpoints in styles.css', () => {
    const cssPath = path.resolve(process.cwd(), 'src/styles.css')
    const css = fs.readFileSync(cssPath, 'utf8')

    // Every var(--name) referenced in styles.css must be defined in :root
    const definedVars = new Set(
      [...css.matchAll(/(--[a-z0-9-]+)\s*:/gi)].map(m => m[1])
    )
    const usedVars = new Set(
      [...css.matchAll(/var\(\s*(--[a-z0-9-]+)\s*\)/gi)].map(m => m[1])
    )
    const missingVars = [...usedVars].filter(v => !definedVars.has(v))
    expect(missingVars).toEqual([])

    // Core layout, spacing, and responsive breakpoint classes must exist
    for (const selector of [
      '.page-header',
      '.page-header-actions',
      '.table-responsive',
      '.ledger-table-container',
      '.dashboard-grid',
      '.btn-sm',
      '.btn-ghost',
      '.btn-ghost-danger',
      '.badge-primary',
      '.form-select',
      '.form-textarea',
      '@media (max-width: 1360px)',
      '@media (max-width: 1180px)',
      '@media (max-width: 960px)',
      '@media (max-width: 768px)',
      '@media (max-width: 640px)',
    ]) {
      expect(css).toContain(selector)
    }
  })
})
