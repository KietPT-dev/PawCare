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
  resolveScheduleStaffLabel,
  resolveServiceCategoryLabel,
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

  it('renders OperationsPage (services, staff, schedules) and MessagesPage headers cleanly', () => {
    const svcHtml = renderToString(React.createElement(OperationsPage, { kind: 'services', token: 'tok' }))
    const staffHtml = renderToString(React.createElement(OperationsPage, { kind: 'staff', token: 'tok' }))
    const schedHtml = renderToString(React.createElement(OperationsPage, { kind: 'schedules', token: 'tok' }))
    const msgHtml = renderToString(React.createElement(MessagesPage, { token: 'tok' }))

    expect(svcHtml).toContain('Dịch vụ &amp; Bảng giá')
    expect(svcHtml).toContain('Thêm dịch vụ mới')
    expect(staffHtml).toContain('Đội ngũ nhân viên')
    expect(schedHtml).toContain('Lịch làm việc &amp; Ca trực')
    expect(schedHtml).toContain('Tạo ca làm việc')
    expect(msgHtml).toContain('Tin nhắn khách hàng')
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
