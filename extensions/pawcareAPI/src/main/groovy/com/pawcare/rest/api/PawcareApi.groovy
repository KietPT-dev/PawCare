package com.pawcare.rest.api

import groovy.json.JsonSlurper
import groovy.json.JsonOutput
import groovy.sql.Sql
import org.bonitasoft.web.extension.rest.RestAPIContext
import org.bonitasoft.web.extension.rest.RestApiController
import org.bonitasoft.web.extension.rest.RestApiResponse
import org.bonitasoft.web.extension.rest.RestApiResponseBuilder

import javax.servlet.http.HttpServletRequest
import javax.servlet.http.HttpServletResponse

class PawcareApi implements RestApiController {

    @Override
    RestApiResponse doHandle(HttpServletRequest request,
                             RestApiResponseBuilder responseBuilder,
                             RestAPIContext context) {
        try {
            def result = Database.withSql { Sql sql ->
                new PawcareService(request, context, sql).dispatch()
            }

            return ApiResponse.json(
                    responseBuilder,
                    HttpServletResponse.SC_OK,
                    result as Serializable
            )
        } catch (ApiException exception) {
            return ApiResponse.error(
                    responseBuilder,
                    exception.status,
                    exception.message
            )
        } catch (Exception exception) {
            exception.printStackTrace()

            return ApiResponse.error(
                    responseBuilder,
                    HttpServletResponse.SC_INTERNAL_SERVER_ERROR,
                    exception.message ?: 'Unexpected server error'
            )
        }
    }
}

class PawcareService {

    private final HttpServletRequest request
    private final RestAPIContext context
    private final Sql sql

    private static final Map<String, Map> RESOURCES = [
            pets: [
                    table : 'pets',
                    fields: [
                            'owner_profile_id', 'name', 'species', 'breed',
                            'gender', 'birth_date', 'weight_kg', 'color', 'medical_notes',
                            'is_active'
                    ]
            ],
            providers: [
                    table : 'providers',
                    fields: [
                            'owner_profile_id', 'provider_type', 'name',
                            'phone', 'email', 'address', 'service_area',
                            'description', 'status', 'rejection_reason', 'is_active'
                    ]
            ],
            categories: [
                    table : 'service_categories',
                    fields: ['name', 'description', 'is_active']
            ],
            services: [
                    table : 'services',
                    fields: [
                            'provider_id', 'category_id', 'name',
                            'description', 'price', 'duration_minutes', 'pet_type_supported',
                            'is_active'
                    ]
            ],
            staff: [
                    table : 'staff',
                    fields: [
                            'provider_id', 'full_name', 'phone', 'email',
                            'skills', 'is_active'
                    ]
            ],
            schedules: [
                    table : 'staff_schedules',
                    fields: [
                            'staff_id', 'start_at', 'end_at', 'status', 'note'
                    ]
            ]
    ]

    PawcareService(HttpServletRequest request,
                   RestAPIContext context,
                   Sql sql) {
        this.request = request
        this.context = context
        this.sql = sql
    }

    Map dispatch() {
        String action = request.requestURI.tokenize('/').last().toLowerCase()
        String method = request.method.toUpperCase()

        if (action == 'health' && method == 'GET') {
            return [
                    success : true,
                    message : 'PawCare API connected to MySQL successfully',
                    database: sql.firstRow('SELECT DATABASE() AS database_name').database_name
            ]
        }

        if (action == 'users-me' && method == 'GET') {
            return currentUserResponse()
        }

        if (action == 'users') {
            return handleUsers(method)
        }

        if (action in ['bookings', 'payments', 'reviews', 'notifications']) {
            return handleMt5(action, method)
        }

        if (action == 'complaints') {
            return handleComplaints(method)
        }

        if (action == 'finance') {
            return handleFinance(method)
        }

        if (action == 'dispute-evidence') {
            return handleDisputeEvidence(method)
        }

        if (action == 'conversation-reports') {
            return handleConversationReports(method)
        }

        if (action == 'conversation-messages') {
            return handleReportedConversationMessages(method)
        }

        if (action == 'ai-risk-scores') {
            return handleAiRiskScores(method)
        }

        if (action == 'ai-risk-score') {
            return handleAiRiskScore(method)
        }

        if (action == 'ai-operational-recommendations') {
            return handleAiOperationalRecommendations(method)
        }

        if (!RESOURCES.containsKey(action)) {
            throw new ApiException(404, "Unknown endpoint: ${action}")
        }

        return handleResource(action, method)
    }

    private Map currentUserResponse() {
        Long bonitaUserId = currentBonitaUserId()
        Map profile = currentProfile(false)

        return [
                bonita_user_id: bonitaUserId,
                profile       : profile,
                mapped        : profile != null
        ]
    }

    private Object handleUsers(String method) {
        switch (method) {
            case 'GET':
                requireAdmin()
                return listUsersAdmin()

            case 'POST':
                requireAdmin()
                return insert('user_profiles', [
                        'bonita_user_id', 'full_name', 'phone', 'email',
                        'address', 'role_code', 'is_active'
                ], requestBody())

            case 'PUT':
                requireAdmin()
                return updateUserAdmin(currentProfile(false), requestBody())

            default:
                throw new ApiException(405, "Method ${method} is not allowed for users")
        }
    }

    private Map updateUserAdmin(Map adminProfile, Map body) {
        Long id = asLong(body.id, 'id')
        Map patch = new LinkedHashMap(body)
        if (patch.containsKey('is_active')) {
            int nextActive = truthy(patch.is_active) ? 1 : 0
            if (nextActive == 0 && (adminProfile?.id != null) && (adminProfile.id as Long) == id) {
                throw new ApiException(400, 'Không thể tự vô hiệu hóa tài khoản Admin đang đăng nhập.')
            }
            patch.is_active = nextActive
        }
        if (patch.containsKey('role_code') && patch.role_code != null) {
            String nextRole = patch.role_code.toString().trim().toUpperCase()
            if (!(nextRole in ['ADMIN', 'PROVIDER', 'CUSTOMER'])) {
                throw new ApiException(400, 'role_code must be ADMIN, PROVIDER, or CUSTOMER')
            }
            patch.role_code = nextRole
        }

        Map updated = update('user_profiles', [
                'full_name', 'phone', 'email', 'address',
                'role_code', 'is_active'
        ], patch)

        if (patch.containsKey('is_active') && (patch.is_active as Integer) == 0) {
            try {
                sql.executeUpdate(
                        'UPDATE refresh_tokens SET revoked_at = CURRENT_TIMESTAMP WHERE profile_id = ? AND revoked_at IS NULL',
                        [id]
                )
            } catch (Exception ignored) {}
        }

        if (adminProfile?.id != null) {
            recordConversationAudit(adminProfile.id as Long, 'ADMIN_USER_UPDATED', 'USER_PROFILE', id,
                    "role=${patch.role_code ?: ''};isActive=${patch.is_active}")
        }
        return updated
    }

    private Map listUsersAdmin() {
        List<String> conditions = []
        List values = []

        String roleCode = query('role_code')?.trim()
        if (roleCode) {
            conditions << 'u.role_code = ?'
            values << roleCode.toUpperCase()
        }

        String isActiveRaw = query('is_active')?.trim()
        if (isActiveRaw != null && !isActiveRaw.isEmpty()) {
            int activeVal = (isActiveRaw == '1' || isActiveRaw.equalsIgnoreCase('true')) ? 1 : 0
            conditions << 'u.is_active = ?'
            values << activeVal
        }

        Long prioritizedExactId = null
        String rawQuery = query('q')?.trim()
        if (rawQuery) {
            String lowered = rawQuery.toLowerCase()
            String likePattern = "%${lowered}%".toString()
            if (lowered.startsWith('#') && lowered.substring(1).trim().isLong()) {
                Long exactId = lowered.substring(1).trim().toLong()
                conditions << 'u.id = ?'
                values << exactId
                prioritizedExactId = exactId
            } else if (lowered.isLong()) {
                Long exactId = lowered.toLong()
                prioritizedExactId = exactId
                conditions << '''(u.id = ? OR CAST(u.id AS CHAR) LIKE ? OR CAST(COALESCE(u.bonita_user_id, '') AS CHAR) LIKE ?
                    OR LOWER(COALESCE(u.full_name, '')) LIKE ?
                    OR LOWER(COALESCE(u.email, '')) LIKE ?
                    OR LOWER(COALESCE(u.phone, '')) LIKE ?
                    OR LOWER(COALESCE(u.role_code, '')) LIKE ?)'''
                values.addAll([exactId, "%${lowered}%".toString(), "%${lowered}%".toString(), likePattern, likePattern, likePattern, likePattern])
            } else {
                conditions << '''(CAST(u.id AS CHAR) LIKE ? OR CAST(COALESCE(u.bonita_user_id, '') AS CHAR) LIKE ?
                    OR LOWER(COALESCE(u.full_name, '')) LIKE ?
                    OR LOWER(COALESCE(u.email, '')) LIKE ?
                    OR LOWER(COALESCE(u.phone, '')) LIKE ?
                    OR LOWER(COALESCE(u.role_code, '')) LIKE ?)'''
                values.addAll([likePattern, likePattern, likePattern, likePattern, likePattern, likePattern])
            }
        }

        String whereSql = conditions.isEmpty() ? '' : (' WHERE ' + conditions.join(' AND '))
        Map statsRow = sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN u.role_code = 'CUSTOMER' THEN 1 ELSE 0 END), 0) AS customers,
                   COALESCE(SUM(CASE WHEN u.role_code = 'PROVIDER' THEN 1 ELSE 0 END), 0) AS providers,
                   COALESCE(SUM(CASE WHEN u.role_code = 'ADMIN' THEN 1 ELSE 0 END), 0) AS admins,
                   COALESCE(SUM(CASE WHEN u.is_active = 1 THEN 1 ELSE 0 END), 0) AS active_count
            FROM user_profiles u${whereSql}
        """.toString(), values)

        long total = (statsRow?.total ?: 0) as long
        long scopeTotal = conditions.isEmpty()
                ? total
                : ((sql.firstRow('SELECT COUNT(*) AS total FROM user_profiles')?.total ?: 0) as long)

        int requestedPage = Math.max(integerQuery('p', integerQuery('page', 0)), 0)
        int count = Math.min(Math.max(integerQuery('c', integerQuery('size', 15)), 1), 500)
        int totalPages = total > 0 ? (int) Math.ceil((total as double) / count) : 1
        int effectivePage = total > 0 ? Math.min(requestedPage, totalPages - 1) : 0
        int offset = effectivePage * count

        List rowParams = new ArrayList(values)
        String orderSql = 'ORDER BY u.id DESC'
        if (prioritizedExactId != null) {
            orderSql = 'ORDER BY (u.id = ?) DESC, u.id DESC'
            rowParams << prioritizedExactId
        }
        rowParams << count
        rowParams << offset

        List rows = sql.rows("""
            SELECT u.*
            FROM user_profiles u${whereSql}
            ${orderSql}
            LIMIT ? OFFSET ?
        """.toString(), rowParams)

        return [
                page      : effectivePage,
                count     : count,
                total     : total,
                scopeTotal: scopeTotal,
                totalPages: totalPages,
                from      : total > 0 ? (offset + 1) : 0,
                to        : total > 0 ? (offset + rows.size()) : 0,
                filtered  : !conditions.isEmpty(),
                stats     : [
                        total     : total,
                        scopeTotal: scopeTotal,
                        customers : (statsRow?.customers ?: 0) as long,
                        providers : (statsRow?.providers ?: 0) as long,
                        admins    : (statsRow?.admins ?: 0) as long,
                        active    : (statsRow?.active_count ?: 0) as long
                ],
                data      : rows
        ]
    }

    private Object handleResource(String resource, String method) {
        Map definition = RESOURCES[resource]

        switch (method) {
            case 'GET':
                return listResource(resource, definition)

            case 'POST':
                return createResource(resource, definition)

            case 'PUT':
                return updateResource(resource, definition)

            case 'DELETE':
                return deleteResource(resource, definition)

            default:
                throw new ApiException(405, "Method ${method} is not allowed for ${resource}")
        }
    }

    private Object listResource(String resource, Map definition) {
        Map profile = currentProfile(false)

        if (resource == 'providers') {
            if (profile != null && isAdmin(profile)) {
                return listProvidersAdmin()
            }
            return listRows(definition.table, "status = 'APPROVED' AND is_active = 1", [])
        }

        if (resource == 'services') {
            return listRows('services s JOIN providers p ON p.id = s.provider_id',
                    "s.is_active = 1 AND p.status = 'APPROVED' AND p.is_active = 1", [], 's.*', 's.id')
        }

        if (resource == 'categories') {
            return listCategories()
        }

        requireProfile(profile)

        switch (resource) {
            case 'pets':
                if (isAdmin(profile)) {
                    return listRows(definition.table, null, null)
                }

                return listRows(
                        definition.table,
                        'owner_profile_id = ?',
                        [profile.id]
                )

            case 'staff':
                if (isAdmin(profile)) {
                    return listRows(definition.table, null, null)
                }

                return listRows(
                        'staff s JOIN providers p ON p.id = s.provider_id',
                        "p.owner_profile_id = ? AND p.status = 'APPROVED' AND p.is_active = 1",
                        [profile.id],
                        's.*',
                        's.id'
                )

            case 'schedules':
                if (isAdmin(profile)) {
                    return listRows(definition.table, null, null)
                }

                return listRows(
                        'staff_schedules ss ' +
                                'JOIN staff s ON s.id = ss.staff_id ' +
                                'JOIN providers p ON p.id = s.provider_id',
                        "p.owner_profile_id = ? AND p.status = 'APPROVED' AND p.is_active = 1",
                        [profile.id],
                        'ss.*',
                        'ss.id'
                )

            default:
                return listRows(definition.table, null, null)
        }
    }

    private Map listProvidersAdmin() {
        List<String> conditions = []
        List values = []

        String statusFilter = query('status')?.trim()?.toUpperCase()
        if (statusFilter) {
            if (statusFilter == 'PENDING') {
                conditions << "p.status IN ('PENDING', 'NEED_MORE_INFO')"
            } else if (statusFilter == 'REJECTED') {
                conditions << "p.status IN ('REJECTED', 'SUSPENDED')"
            } else {
                conditions << 'p.status = ?'
                values << statusFilter
            }
        }

        Long prioritizedExactId = null
        String rawQuery = query('q')?.trim()
        if (rawQuery) {
            String lowered = rawQuery.toLowerCase()
            String likePattern = "%${lowered}%".toString()
            if (lowered.startsWith('#') && lowered.substring(1).trim().isLong()) {
                Long exactId = lowered.substring(1).trim().toLong()
                conditions << 'p.id = ?'
                values << exactId
                prioritizedExactId = exactId
            } else if (lowered.isLong()) {
                Long exactId = lowered.toLong()
                prioritizedExactId = exactId
                conditions << '''(p.id = ? OR CAST(p.id AS CHAR) LIKE ?
                    OR LOWER(COALESCE(p.name, '')) LIKE ?
                    OR LOWER(COALESCE(p.email, '')) LIKE ?
                    OR LOWER(COALESCE(p.phone, '')) LIKE ?
                    OR LOWER(COALESCE(p.address, '')) LIKE ?
                    OR LOWER(COALESCE(p.service_area, '')) LIKE ?)'''
                values.addAll([exactId, "%${lowered}%".toString(), likePattern, likePattern, likePattern, likePattern, likePattern])
            } else {
                conditions << '''(CAST(p.id AS CHAR) LIKE ?
                    OR LOWER(COALESCE(p.name, '')) LIKE ?
                    OR LOWER(COALESCE(p.email, '')) LIKE ?
                    OR LOWER(COALESCE(p.phone, '')) LIKE ?
                    OR LOWER(COALESCE(p.address, '')) LIKE ?
                    OR LOWER(COALESCE(p.service_area, '')) LIKE ?)'''
                values.addAll([likePattern, likePattern, likePattern, likePattern, likePattern, likePattern])
            }
        }

        String whereSql = conditions.isEmpty() ? '' : (' WHERE ' + conditions.join(' AND '))
        Map globalRow = sql.firstRow('''
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN status IN ('PENDING', 'NEED_MORE_INFO') THEN 1 ELSE 0 END), 0) AS pending_count,
                   COALESCE(SUM(CASE WHEN status = 'APPROVED' THEN 1 ELSE 0 END), 0) AS approved_count,
                   COALESCE(SUM(CASE WHEN status IN ('REJECTED', 'SUSPENDED') THEN 1 ELSE 0 END), 0) AS rejected_count
            FROM providers
        ''')
        Map filteredRow = conditions.isEmpty() ? globalRow : sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN p.status IN ('PENDING', 'NEED_MORE_INFO') THEN 1 ELSE 0 END), 0) AS pending_count,
                   COALESCE(SUM(CASE WHEN p.status = 'APPROVED' THEN 1 ELSE 0 END), 0) AS approved_count,
                   COALESCE(SUM(CASE WHEN p.status IN ('REJECTED', 'SUSPENDED') THEN 1 ELSE 0 END), 0) AS rejected_count
            FROM providers p${whereSql}
        """.toString(), values)

        long total = (filteredRow?.total ?: 0) as long
        long scopeTotal = (globalRow?.total ?: 0) as long
        int requestedPage = Math.max(integerQuery('p', integerQuery('page', 0)), 0)
        int count = Math.min(Math.max(integerQuery('c', integerQuery('size', 15)), 1), 500)
        int totalPages = total > 0 ? (int) Math.ceil((total as double) / count) : 1
        int effectivePage = total > 0 ? Math.min(requestedPage, totalPages - 1) : 0
        int offset = effectivePage * count

        List rowParams = new ArrayList(values)
        String orderSql = 'ORDER BY p.id DESC'
        if (prioritizedExactId != null) {
            orderSql = 'ORDER BY (p.id = ?) DESC, p.id DESC'
            rowParams << prioritizedExactId
        }
        rowParams << count
        rowParams << offset

        List rows = sql.rows("""
            SELECT p.*
            FROM providers p${whereSql}
            ${orderSql}
            LIMIT ? OFFSET ?
        """.toString(), rowParams)

        return [
                page      : effectivePage,
                count     : count,
                total     : total,
                scopeTotal: scopeTotal,
                totalPages: totalPages,
                from      : total > 0 ? (offset + 1) : 0,
                to        : total > 0 ? (offset + rows.size()) : 0,
                filtered  : !conditions.isEmpty(),
                stats     : [
                        total         : total,
                        scopeTotal    : scopeTotal,
                        pending       : (filteredRow?.pending_count ?: 0) as long,
                        approved      : (filteredRow?.approved_count ?: 0) as long,
                        rejected      : (filteredRow?.rejected_count ?: 0) as long,
                        globalPending : (globalRow?.pending_count ?: 0) as long,
                        globalApproved: (globalRow?.approved_count ?: 0) as long,
                        globalRejected: (globalRow?.rejected_count ?: 0) as long
                ],
                data      : rows
        ]
    }

    private Map listCategories() {
        List<String> conditions = []
        List values = []

        String rawQuery = query('q')?.trim()
        if (rawQuery) {
            String lowered = rawQuery.toLowerCase()
            String likePattern = "%${lowered}%".toString()
            if (lowered.startsWith('#') && lowered.substring(1).trim().isLong()) {
                conditions << 'c.id = ?'
                values << lowered.substring(1).trim().toLong()
            } else {
                conditions << '''(CAST(c.id AS CHAR) LIKE ?
                    OR LOWER(COALESCE(c.name, '')) LIKE ?
                    OR LOWER(COALESCE(c.description, '')) LIKE ?)'''
                values.addAll([likePattern, likePattern, likePattern])
            }
        }

        String whereSql = conditions.isEmpty() ? '' : (' WHERE ' + conditions.join(' AND '))
        Map globalRow = sql.firstRow('''
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN is_active = 1 OR is_active IS NULL THEN 1 ELSE 0 END), 0) AS active_count
            FROM service_categories
        ''')
        Map filteredRow = conditions.isEmpty() ? globalRow : sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN c.is_active = 1 OR c.is_active IS NULL THEN 1 ELSE 0 END), 0) AS active_count
            FROM service_categories c${whereSql}
        """.toString(), values)

        long total = (filteredRow?.total ?: 0) as long
        long scopeTotal = (globalRow?.total ?: 0) as long
        int requestedPage = Math.max(integerQuery('p', integerQuery('page', 0)), 0)
        int count = Math.min(Math.max(integerQuery('c', integerQuery('size', 20)), 1), 500)
        int totalPages = total > 0 ? (int) Math.ceil((total as double) / count) : 1
        int effectivePage = total > 0 ? Math.min(requestedPage, totalPages - 1) : 0
        int offset = effectivePage * count

        List rowParams = new ArrayList(values)
        rowParams << count
        rowParams << offset

        List rows = sql.rows("""
            SELECT c.*
            FROM service_categories c${whereSql}
            ORDER BY c.id DESC
            LIMIT ? OFFSET ?
        """.toString(), rowParams)

        long activeCount = (filteredRow?.active_count ?: 0) as long
        return [
                page      : effectivePage,
                count     : count,
                total     : total,
                scopeTotal: scopeTotal,
                totalPages: totalPages,
                from      : total > 0 ? (offset + 1) : 0,
                to        : total > 0 ? (offset + rows.size()) : 0,
                filtered  : !conditions.isEmpty(),
                stats     : [
                        total        : total,
                        scopeTotal   : scopeTotal,
                        activeCount  : activeCount,
                        inactiveCount: Math.max(0L, total - activeCount),
                        globalTotal  : scopeTotal,
                        globalActive : (globalRow?.active_count ?: 0) as long
                ],
                data      : rows
        ]
    }

    private Map createResource(String resource, Map definition) {
        Map profile = requireProfile(currentProfile(false))
        Map body = requestBody()

        switch (resource) {
            case 'pets':
                requireRole(profile, ['CUSTOMER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    body.owner_profile_id = profile.id
                }
                break

            case 'providers':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    body.owner_profile_id = profile.id
                    body.status = 'PENDING'
                }
                break

            case 'categories':
                requireAdmin()
                break

            case 'services':
            case 'staff':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    body.provider_id = ownedProviderId(profile)
                }
                break

            case 'schedules':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertStaffBelongsToProvider(
                            asLong(body.staff_id, 'staff_id'),
                            ownedProviderId(profile)
                    )
                }
                break
        }

        return insert(definition.table, definition.fields, body)
    }

    private Map updateResource(String resource, Map definition) {
        Map profile = requireProfile(currentProfile(false))
        Map body = requestBody()
        Long id = asLong(body.id, 'id')

        switch (resource) {
            case 'pets':
                requireRole(profile, ['CUSTOMER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertPetOwner(id, profile.id as Long)
                }
                break

            case 'providers':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (isAdmin(profile) && body.containsKey('status')) {
                    return decideProviderAdmin(profile, id, body)
                }
                // Non-admin profile edits cannot directly mutate canonical approval fields.
                body.remove('status')
                body.remove('is_active')
                body.remove('approval_decided_at')
                body.remove('approval_review_note')
                body.remove('rejection_reason')
                if (!isAdmin(profile)) {
                    assertProviderOwner(id, profile.id as Long)
                    body.remove('owner_profile_id')
                }
                break

            case 'categories':
                requireAdmin()
                break

            case 'services':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertServiceOwner(id, ownedProviderId(profile))
                    body.provider_id = ownedProviderId(profile)
                }
                break

            case 'staff':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertStaffOwner(id, ownedProviderId(profile))
                    body.provider_id = ownedProviderId(profile)
                }
                break

            case 'schedules':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertScheduleOwner(id, ownedProviderId(profile))
                    if (body.staff_id) {
                        assertStaffBelongsToProvider(
                                asLong(body.staff_id, 'staff_id'),
                                ownedProviderId(profile)
                        )
                    }
                }
                break
        }

        return update(definition.table, definition.fields, body)
    }

    private Map decideProviderAdmin(Map adminProfile, Long id, Map body) {
        String decision = requiredText(body.status, 'status').toUpperCase()
        if (!(decision in ['APPROVED', 'REJECTED'])) {
            throw new ApiException(400, 'Provider decision status must be APPROVED or REJECTED')
        }
        String rawNote = (body.rejection_reason != null ? body.rejection_reason : body.approval_review_note)?.toString()?.trim()
        String note = rawNote ? rawNote : null

        Map outcome = null
        Long bonitaCaseId = null
        sql.withTransaction {
            Map provider = sql.firstRow('SELECT * FROM providers WHERE id = ? FOR UPDATE', [id])
            if (provider == null) {
                throw new ApiException(404, 'Provider not found')
            }
            bonitaCaseId = provider.bonita_case_id != null ? (provider.bonita_case_id as Long) : null
            String current = (provider.status ?: '').toString().toUpperCase()
            if (current == decision) {
                outcome = [
                        success   : true,
                        id        : id,
                        status    : decision,
                        idempotent: true,
                        data      : new LinkedHashMap(provider)
                ]
                return
            }

            if (decision == 'APPROVED') {
                sql.executeUpdate('''
                    UPDATE providers
                    SET status = 'APPROVED',
                        is_active = 1,
                        rejection_reason = NULL,
                        approval_review_note = COALESCE(?, approval_review_note),
                        approval_decided_at = CURRENT_TIMESTAMP,
                        updated_at = CURRENT_TIMESTAMP
                    WHERE id = ?
                ''', [note, id])
            } else {
                String rejectionReason = note ?: 'Hồ sơ đăng ký Provider chưa đạt yêu cầu phê duyệt'
                sql.executeUpdate('''
                    UPDATE providers
                    SET status = 'REJECTED',
                        is_active = 0,
                        rejection_reason = ?,
                        approval_review_note = ?,
                        approval_decided_at = CURRENT_TIMESTAMP,
                        updated_at = CURRENT_TIMESTAMP
                    WHERE id = ?
                ''', [rejectionReason, note ?: rejectionReason, id])
            }

            Long ownerProfileId = provider.owner_profile_id != null ? (provider.owner_profile_id as Long) : null
            if (ownerProfileId != null) {
                boolean approved = (decision == 'APPROVED')
                String title = approved ? 'Hồ sơ Provider đã được duyệt' : 'Hồ sơ Provider chưa được duyệt'
                String content = approved
                        ? 'Tài khoản Provider của bạn đã sẵn sàng hoạt động.'
                        : 'Vui lòng xem ghi chú của quản trị viên và cập nhật hồ sơ.'
                String dedupeKey = "provider-approval-${id}-${decision}".toString()
                try {
                    sql.executeInsert('''
                        INSERT IGNORE INTO notifications
                            (recipient_profile_id, title, content, notification_type, reference_type, reference_id, dedupe_key)
                        VALUES (?, ?, ?, 'PROVIDER_APPROVAL', 'PROVIDER', ?, ?)
                    ''', [ownerProfileId, title, content, id, dedupeKey])
                } catch (Exception ignored) {
                    notifyProfile(ownerProfileId, title, content, 'PROVIDER_APPROVAL', 'PROVIDER', id)
                }
            }

            try {
                Map auditPayload = [decision: decision]
                if (bonitaCaseId != null) auditPayload.bonitaCaseId = bonitaCaseId
                if (note) auditPayload.reviewNote = note
                sql.executeInsert('''
                    INSERT INTO audit_logs (actor_profile_id, action_type, entity_type, entity_id, details_json)
                    VALUES (?, ?, 'PROVIDER', ?, CAST(? AS JSON))
                ''', [adminProfile?.id, decision == 'APPROVED' ? 'PROVIDER_APPROVED_BY_ADMIN' : 'PROVIDER_REJECTED_BY_ADMIN',
                      id, JsonOutput.toJson(auditPayload)])
            } catch (Exception ignored) {}

            Map refreshed = sql.firstRow('SELECT * FROM providers WHERE id = ?', [id])
            outcome = [
                    success   : true,
                    id        : id,
                    status    : decision,
                    idempotent: false,
                    data      : refreshed != null ? new LinkedHashMap(refreshed) : [id: id, status: decision]
            ]
        }

        // Advance any active Bonita ProviderApproval human task ('Xét duyệt') if present on this case.
        if (bonitaCaseId != null && context?.apiClient?.processAPI != null) {
            try {
                def processAPI = context.apiClient.processAPI
                def tasks = processAPI.getHumanTaskInstances(bonitaCaseId, 'Xét duyệt', 0, 10) ?: []
                Long actorUserId = currentBonitaUserId()
                for (def task : tasks) {
                    String st = (task?.state ?: '').toString().toLowerCase()
                    if (st == 'ready' || st == 'initializing' || st == 'executing') {
                        if (actorUserId != null && actorUserId > 0) {
                            processAPI.assignUserTask(task.id as long, actorUserId as long)
                        }
                        Map<String, Serializable> contractInputs = new LinkedHashMap<>()
                        contractInputs.put('decision', decision as Serializable)
                        contractInputs.put('reviewNote', (note ?: '') as Serializable)
                        processAPI.executeUserTask(task.id as long, contractInputs)
                        break
                    }
                }
            } catch (Exception ignored) {
                // Canonical DB state is already committed; missing/closed Bonita case must not fail approval.
            }
        }

        return outcome
    }

    private Map deleteResource(String resource, Map definition) {
        Map profile = requireProfile(currentProfile(false))
        Long id = asLong(query('id'), 'id')

        switch (resource) {
            case 'pets':
                requireRole(profile, ['CUSTOMER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertPetOwner(id, profile.id as Long)
                }
                break

            case 'providers':
                throw new ApiException(409,
                        'Provider status is controlled by the ProviderApproval workflow')

            case 'categories':
                requireAdmin()
                break

            case 'services':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertServiceOwner(id, ownedProviderId(profile))
                }
                break

            case 'staff':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertStaffOwner(id, ownedProviderId(profile))
                }
                break

            case 'schedules':
                requireRole(profile, ['PROVIDER', 'ADMIN'])
                if (!isAdmin(profile)) {
                    assertScheduleOwner(id, ownedProviderId(profile))
                }
                break
        }

        int affected = sql.executeUpdate(
                "DELETE FROM ${definition.table} WHERE id = ?".toString(),
                [id]
        )

        if (affected == 0) {
            throw new ApiException(404, 'Record not found')
        }

        return [success: true, id: id]
    }

    private Object handleMt5(String resource, String method) {
        switch (resource) {
            case 'bookings':
                return handleBookings(method)
            case 'payments':
                return handlePayments(method)
            case 'reviews':
                return handleReviews(method)
            case 'notifications':
                return handleNotifications(method)
            default:
                throw new ApiException(404, "Unknown endpoint: ${resource}")
        }
    }

    private Object handleBookings(String method) {
        Map profile = requireProfile(currentProfile(false))
        switch (method) {
            case 'GET':
                return listBookings(profile)
            case 'POST':
                return createBooking(profile, requestBody())
            case 'PUT':
                return updateBooking(profile, requestBody())
            case 'DELETE':
                return cancelBooking(profile, asLong(query('id'), 'id'))
            default:
                throw new ApiException(405, "Method ${method} is not allowed for bookings")
        }
    }

    private Map listBookings(Map profile) {
        List<String> conditions = []
        List values = []
        if (!isAdmin(profile)) {
            if (profile.role_code == 'CUSTOMER') {
                conditions << 'b.customer_profile_id = ?'
                values << profile.id
            } else if (profile.role_code == 'PROVIDER') {
                conditions << 'p.owner_profile_id = ?'
                values << profile.id
            } else {
                throw new ApiException(403, 'You do not have permission to view bookings')
            }
        }

        List<String> baseScopeConditions = new ArrayList<>(conditions)
        List baseScopeValues = new ArrayList(values)

        String status = query('status')?.trim()
        if (status) {
            conditions << 'b.status = ?'
            values << status.toUpperCase()
        }

        String bookingDate = query('date')?.trim()
        if (bookingDate) {
            if (!(bookingDate ==~ /\d{4}-\d{2}-\d{2}/)) {
                throw new ApiException(400, 'date must use YYYY-MM-DD format')
            }
            conditions << 'DATE(b.booking_start) = ?'
            values << bookingDate
        }

        Long prioritizedExactId = null
        String rawQuery = query('q')?.trim()
        if (rawQuery) {
            String lowered = rawQuery.toLowerCase()
            String likePattern = "%${lowered}%".toString()
            if (lowered.startsWith('#') && lowered.substring(1).trim().isLong()) {
                Long exactId = lowered.substring(1).trim().toLong()
                conditions << 'b.id = ?'
                values << exactId
                prioritizedExactId = exactId
            } else if (lowered.isLong()) {
                Long exactId = lowered.toLong()
                prioritizedExactId = exactId
                conditions << '''(b.id = ? OR CAST(b.id AS CHAR) LIKE ? OR b.customer_profile_id = ?
                    OR LOWER(p.name) LIKE ? OR LOWER(b.status) LIKE ?
                    OR LOWER(COALESCE(b.customer_note, '')) LIKE ?
                    OR LOWER(COALESCE(b.provider_note, '')) LIKE ?
                    OR LOWER(COALESCE(u.full_name, '')) LIKE ?)'''
                values.addAll([exactId, "%${lowered}%".toString(), exactId, likePattern, likePattern, likePattern, likePattern, likePattern])
            } else {
                conditions << '''(CAST(b.id AS CHAR) LIKE ?
                    OR LOWER(p.name) LIKE ? OR LOWER(b.status) LIKE ?
                    OR LOWER(COALESCE(b.customer_note, '')) LIKE ?
                    OR LOWER(COALESCE(b.provider_note, '')) LIKE ?
                    OR LOWER(COALESCE(u.full_name, '')) LIKE ?)'''
                values.addAll([likePattern, likePattern, likePattern, likePattern, likePattern, likePattern])
            }
        }

        String fromTables = '''bookings b
            JOIN providers p ON p.id = b.provider_id
            LEFT JOIN user_profiles u ON u.id = b.customer_profile_id'''
        String whereSql = conditions.isEmpty() ? '' : (' WHERE ' + conditions.join(' AND '))
        String baseWhereSql = baseScopeConditions.isEmpty() ? '' : (' WHERE ' + baseScopeConditions.join(' AND '))

        Map statsRow = sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN b.status = 'COMPLETED' THEN 1 ELSE 0 END), 0) AS completed,
                   COALESCE(SUM(CASE WHEN b.status IN ('CANCELLED', 'REJECTED', 'DISPUTED', 'EXPIRED') THEN 1 ELSE 0 END), 0) AS cancelled_or_disputed,
                   COALESCE(SUM(CASE WHEN b.status NOT IN ('COMPLETED', 'CANCELLED', 'REJECTED', 'DISPUTED', 'EXPIRED') THEN 1 ELSE 0 END), 0) AS active,
                   COALESCE(SUM(b.estimated_price), 0) AS total_amount
            FROM ${fromTables}${whereSql}
        """.toString(), values)

        long total = (statsRow?.total ?: 0) as long
        long scopeTotal = (conditions.size() == baseScopeConditions.size())
                ? total
                : ((sql.firstRow("SELECT COUNT(*) AS total FROM ${fromTables}${baseWhereSql}".toString(), baseScopeValues)?.total ?: 0) as long)

        int requestedPage = Math.max(integerQuery('p', integerQuery('page', 0)), 0)
        int count = Math.min(Math.max(integerQuery('c', integerQuery('size', 20)), 1), 100)
        int totalPages = total > 0 ? (int) Math.ceil((total as double) / count) : 1
        int effectivePage = total > 0 ? Math.min(requestedPage, totalPages - 1) : 0
        int offset = effectivePage * count

        List rowParams = new ArrayList(values)
        String orderSql = 'ORDER BY b.id DESC'
        if (prioritizedExactId != null) {
            orderSql = 'ORDER BY (b.id = ?) DESC, b.id DESC'
            rowParams << prioritizedExactId
        }
        rowParams << count
        rowParams << offset

        List rows = sql.rows("""
            SELECT b.*, p.name AS provider_name, u.full_name AS customer_name
            FROM ${fromTables}${whereSql}
            ${orderSql}
            LIMIT ? OFFSET ?
        """.toString(), rowParams)

        return [
                page      : effectivePage,
                count     : count,
                total     : total,
                scopeTotal: scopeTotal,
                totalPages: totalPages,
                from      : total > 0 ? (offset + 1) : 0,
                to        : total > 0 ? (offset + rows.size()) : 0,
                filtered  : (conditions.size() > baseScopeConditions.size()),
                stats     : [
                        total              : total,
                        scopeTotal         : scopeTotal,
                        active             : (statsRow?.active ?: 0) as long,
                        completed          : (statsRow?.completed ?: 0) as long,
                        cancelledOrDisputed: (statsRow?.cancelled_or_disputed ?: 0) as long,
                        totalAmount        : statsRow?.total_amount ?: 0G
                ],
                data      : rows
        ]
    }

    private Map createBooking(Map profile, Map body) {
        requireRole(profile, ['CUSTOMER'])
        Long petId = asLong(body.pet_id, 'pet_id')
        Long providerId = asLong(body.provider_id, 'provider_id')
        Long serviceId = asLong(body.service_id, 'service_id')
        String bookingStart = requiredText(body.booking_start, 'booking_start')
        assertPetOwner(petId, profile.id as Long)
        Map service = sql.firstRow(
                'SELECT id, provider_id, price, duration_minutes FROM services WHERE id = ? AND provider_id = ? AND is_active = 1',
                [serviceId, providerId]
        )
        if (service == null) {
            throw new ApiException(400, 'Service must be active and belong to the selected provider')
        }
        Long staffId = body.staff_id ? asLong(body.staff_id, 'staff_id') : null
        if (staffId != null) {
            assertStaffBelongsToProvider(staffId, providerId)
            assertStaffIsAvailable(staffId, bookingStart, service.duration_minutes as Integer)
        }
        String bookingEnd = body.booking_end?.toString()?.trim()
        if (!bookingEnd) {
            bookingEnd = sql.firstRow('SELECT DATE_ADD(?, INTERVAL ? MINUTE) AS value',
                    [bookingStart, service.duration_minutes]).value?.toString()
        }
        List keys = sql.executeInsert('''
            INSERT INTO bookings (customer_profile_id, pet_id, provider_id, service_id, staff_id,
                                  booking_start, booking_end, estimated_price, customer_note)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''', [profile.id, petId, providerId, serviceId, staffId, bookingStart, bookingEnd,
              service.price, body.customer_note])
        Long bookingId = keys[0][0] as Long
        addBookingHistory(bookingId, null, 'PENDING', profile.id as Long, 'Customer created booking')
        Map provider = sql.firstRow('SELECT owner_profile_id FROM providers WHERE id = ?', [providerId])
        notifyProfile(provider.owner_profile_id as Long, 'New booking request',
                "A customer created booking #${bookingId}", 'BOOKING', 'BOOKING', bookingId)
        return [success: true, id: bookingId, data: bookingById(bookingId)]
    }

    private Map updateBooking(Map profile, Map body) {
        Long bookingId = asLong(body.id, 'id')
        Map booking = bookingById(bookingId)
        String previous = booking.status as String
        String next = requiredText(body.status, 'status').toUpperCase()
        boolean ownerCustomer = booking.customer_profile_id as Long == profile.id as Long
        boolean ownerProvider = providerOwnedByProfile(booking.provider_id as Long, profile.id as Long)

        if (isAdmin(profile)) {
            // Admin may apply any valid business transition.
        } else if (ownerProvider && profile.role_code == 'PROVIDER') {
            if (!(next in ['CONFIRMED', 'REJECTED', 'CHECKED_IN', 'IN_SERVICE', 'COMPLETED'])) {
                throw new ApiException(403, 'Provider cannot set this booking status')
            }
        } else if (ownerCustomer && profile.role_code == 'CUSTOMER' && next == 'CANCELLED') {
            // Customer cancellation is allowed before service completion.
        } else {
            throw new ApiException(403, 'You do not have permission to update this booking')
        }
        assertBookingTransition(previous, next)
        sql.executeUpdate('''
            UPDATE bookings
            SET status = ?, provider_note = COALESCE(?, provider_note),
                cancel_reason = CASE WHEN ? = 'CANCELLED' THEN ? ELSE cancel_reason END,
                updated_at = CURRENT_TIMESTAMP
            WHERE id = ?
        ''', [next, body.provider_note, next, body.cancel_reason, bookingId])
        addBookingHistory(bookingId, previous, next, profile.id as Long, body.note?.toString())
        notifyProfile(booking.customer_profile_id as Long, 'Booking status updated',
                "Booking #${bookingId} is now ${next}", 'BOOKING', 'BOOKING', bookingId)
        return [success: true, id: bookingId, data: bookingById(bookingId)]
    }

    private Map cancelBooking(Map profile, Long bookingId) {
        Map booking = bookingById(bookingId)
        boolean allowed = isAdmin(profile) ||
                ((booking.customer_profile_id as Long) == (profile.id as Long) && profile.role_code == 'CUSTOMER')
        if (!allowed) {
            throw new ApiException(403, 'You do not have permission to cancel this booking')
        }
        String previous = booking.status as String
        assertBookingTransition(previous, 'CANCELLED')
        String reason = query('reason') ?: 'Cancelled by user'
        sql.executeUpdate('UPDATE bookings SET status = ?, cancel_reason = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?',
                ['CANCELLED', reason, bookingId])
        addBookingHistory(bookingId, previous, 'CANCELLED', profile.id as Long, reason)
        return [success: true, id: bookingId, data: bookingById(bookingId)]
    }

    private Object handlePayments(String method) {
        Map profile = requireProfile(currentProfile(false))
        switch (method) {
            case 'GET': return listPayments(profile)
            case 'POST': return createPayment(profile, requestBody())
            case 'PUT': return simulatePayment(profile, requestBody())
            default: throw new ApiException(405, "Method ${method} is not allowed for payments")
        }
    }

    private Map listPayments(Map profile) {
        String where = ''
        List values = []
        if (!isAdmin(profile)) {
            if (profile.role_code == 'CUSTOMER') {
                where = 'b.customer_profile_id = ?'
                values << profile.id
            } else if (profile.role_code == 'PROVIDER') {
                where = 'pr.owner_profile_id = ?'
                values << profile.id
            } else {
                throw new ApiException(403, 'You do not have permission to view payments')
            }
        }
        return listRows('payments pay JOIN bookings b ON b.id = pay.booking_id JOIN providers pr ON pr.id = b.provider_id',
                where, values, 'pay.*, b.status AS booking_status', 'pay.id')
    }

    private Map createPayment(Map profile, Map body) {
        requireRole(profile, ['CUSTOMER'])
        Long bookingId = asLong(body.booking_id, 'booking_id')
        Map booking = bookingById(bookingId)
        if ((booking.customer_profile_id as Long) != (profile.id as Long)) {
            throw new ApiException(403, 'You can only pay for your own booking')
        }
        if (!(booking.status in ['PENDING', 'CONFIRMED'])) {
            throw new ApiException(400, 'Payment can only be created for a pending or confirmed booking')
        }
        if (sql.firstRow('SELECT id FROM payments WHERE booking_id = ?', [bookingId])) {
            throw new ApiException(409, 'A payment already exists for this booking')
        }
        String method = requiredText(body.payment_method, 'payment_method').toUpperCase()
        if (!(method in ['MOCK_CASH', 'MOCK_CARD', 'MOCK_EWALLET'])) {
            throw new ApiException(400, 'payment_method must be MOCK_CASH, MOCK_CARD, or MOCK_EWALLET')
        }
        List keys = sql.executeInsert('INSERT INTO payments (booking_id, amount, payment_method) VALUES (?, ?, ?)',
                [bookingId, booking.estimated_price, method])
        Long id = keys[0][0] as Long
        return [success: true, id: id, data: sql.firstRow('SELECT * FROM payments WHERE id = ?', [id])]
    }

    private Map simulatePayment(Map profile, Map body) {
        Long paymentId = asLong(body.id, 'id')
        Map payment = sql.firstRow('''
            SELECT pay.*, b.customer_profile_id, b.provider_id
            FROM payments pay JOIN bookings b ON b.id = pay.booking_id WHERE pay.id = ?
        ''', [paymentId])
        if (payment == null) throw new ApiException(404, 'Payment not found')
        boolean owner = profile.role_code == 'CUSTOMER' &&
                (payment.customer_profile_id as Long) == (profile.id as Long)
        if (!(owner || isAdmin(profile))) throw new ApiException(403, 'You do not have permission to simulate this payment')
        String status = requiredText(body.status, 'status').toUpperCase()
        if (!(status in ['PAID', 'FAILED', 'REFUNDED'])) throw new ApiException(400, 'status must be PAID, FAILED, or REFUNDED')
        if (status == 'REFUNDED' && !isAdmin(profile)) throw new ApiException(403, 'Only an admin can refund a payment')
        String reference = body.transaction_reference?.toString()?.trim() ?: "MOCK-${paymentId}-${System.currentTimeMillis()}"
        sql.executeUpdate('''
            UPDATE payments SET status = ?, transaction_reference = ?,
            paid_at = CASE WHEN ? = 'PAID' THEN CURRENT_TIMESTAMP ELSE paid_at END,
            updated_at = CURRENT_TIMESTAMP WHERE id = ?
        ''', [status, reference, status, paymentId])
        notifyProfile(payment.customer_profile_id as Long, 'Payment updated',
                "Payment #${paymentId} is ${status}", 'PAYMENT', 'PAYMENT', paymentId)
        return [success: true, id: paymentId, data: sql.firstRow('SELECT * FROM payments WHERE id = ?', [paymentId])]
    }

    private Object handleReviews(String method) {
        Map profile = currentProfile(false)
        switch (method) {
            case 'GET': return listRows('reviews', 'is_visible = 1', [])
            case 'POST': return createReview(requireProfile(profile), requestBody())
            case 'PUT': return updateReview(requireProfile(profile), requestBody())
            case 'DELETE': return deleteReview(requireProfile(profile), asLong(query('id'), 'id'))
            default: throw new ApiException(405, "Method ${method} is not allowed for reviews")
        }
    }

    private Map createReview(Map profile, Map body) {
        requireRole(profile, ['CUSTOMER'])
        Long bookingId = asLong(body.booking_id, 'booking_id')
        Map booking = bookingById(bookingId)
        if ((booking.customer_profile_id as Long) != (profile.id as Long) || booking.status != 'COMPLETED') {
            throw new ApiException(403, 'You can review only your own completed booking')
        }
        if (sql.firstRow('SELECT id FROM reviews WHERE booking_id = ?', [bookingId])) {
            throw new ApiException(409, 'This booking already has a review')
        }
        int rating = integerBody(body.rating, 'rating')
        if (rating < 1 || rating > 5) throw new ApiException(400, 'rating must be between 1 and 5')
        List keys = sql.executeInsert('''
            INSERT INTO reviews (booking_id, customer_profile_id, provider_id, rating, comment)
            VALUES (?, ?, ?, ?, ?)
        ''', [bookingId, profile.id, booking.provider_id, rating, body.comment])
        Long id = keys[0][0] as Long
        Map provider = sql.firstRow('SELECT owner_profile_id FROM providers WHERE id = ?', [booking.provider_id])
        notifyProfile(provider.owner_profile_id as Long, 'New review received',
                "Booking #${bookingId} received a ${rating}-star review", 'REVIEW', 'REVIEW', id)
        return [success: true, id: id, data: sql.firstRow('SELECT * FROM reviews WHERE id = ?', [id])]
    }

    private Map updateReview(Map profile, Map body) {
        Long id = asLong(body.id, 'id')
        Map review = sql.firstRow('SELECT * FROM reviews WHERE id = ?', [id])
        if (review == null) throw new ApiException(404, 'Review not found')
        boolean owner = profile.role_code == 'CUSTOMER' && (review.customer_profile_id as Long) == (profile.id as Long)
        if (!(owner || isAdmin(profile))) throw new ApiException(403, 'You do not have permission to update this review')
        List values = []
        String set = ''
        if (body.containsKey('rating')) {
            int rating = integerBody(body.rating, 'rating')
            if (rating < 1 || rating > 5) throw new ApiException(400, 'rating must be between 1 and 5')
            set += 'rating = ?'; values << rating
        }
        if (body.containsKey('comment')) { set += set ? ', comment = ?' : 'comment = ?'; values << body.comment }
        if (isAdmin(profile) && body.containsKey('is_visible')) { set += set ? ', is_visible = ?' : 'is_visible = ?'; values << body.is_visible }
        if (!set) throw new ApiException(400, 'No valid fields to update')
        values << id
        sql.executeUpdate("UPDATE reviews SET ${set}, updated_at = CURRENT_TIMESTAMP WHERE id = ?".toString(), values)
        return [success: true, id: id, data: sql.firstRow('SELECT * FROM reviews WHERE id = ?', [id])]
    }

    private Map deleteReview(Map profile, Long id) {
        Map review = sql.firstRow('SELECT * FROM reviews WHERE id = ?', [id])
        if (review == null) throw new ApiException(404, 'Review not found')
        boolean owner = profile.role_code == 'CUSTOMER' && (review.customer_profile_id as Long) == (profile.id as Long)
        if (!(owner || isAdmin(profile))) throw new ApiException(403, 'You do not have permission to delete this review')
        sql.executeUpdate('DELETE FROM reviews WHERE id = ?', [id])
        return [success: true, id: id]
    }

    private Object handleComplaints(String method) {
        Map profile = requireProfile(currentProfile(false))
        switch (method) {
            case 'GET':
                if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')
                return listComplaintsAdmin()
            case 'POST':
                return createComplaint(profile, requestBody())
            case 'PUT':
                return updateComplaint(profile, requestBody())
            default:
                throw new ApiException(405, "Method ${method} is not allowed for complaints")
        }
    }

    private Map listComplaintsAdmin() {
        List<String> conditions = []
        List values = []

        String statusFilter = query('status')?.trim()?.toUpperCase()
        if (statusFilter) {
            conditions << 'c.status = ?'
            values << statusFilter
        }

        Long prioritizedExactId = null
        String rawQuery = query('q')?.trim()
        if (rawQuery) {
            String lowered = rawQuery.toLowerCase()
            String likePattern = "%${lowered}%".toString()
            if (lowered.startsWith('#') && lowered.substring(1).trim().isLong()) {
                Long exactId = lowered.substring(1).trim().toLong()
                conditions << '(c.id = ? OR c.booking_id = ?)'
                values.addAll([exactId, exactId])
                prioritizedExactId = exactId
            } else if (lowered.isLong()) {
                Long exactId = lowered.toLong()
                prioritizedExactId = exactId
                conditions << '''(c.id = ? OR c.booking_id = ?
                    OR CAST(c.id AS CHAR) LIKE ? OR CAST(COALESCE(c.booking_id, '') AS CHAR) LIKE ?
                    OR LOWER(COALESCE(u.full_name, '')) LIKE ?
                    OR LOWER(COALESCE(u.email, '')) LIKE ?
                    OR LOWER(COALESCE(p.name, '')) LIKE ?
                    OR LOWER(COALESCE(c.content, '')) LIKE ?
                    OR LOWER(COALESCE(c.admin_response, '')) LIKE ?
                    OR LOWER(COALESCE(c.status, '')) LIKE ?)'''
                values.addAll([exactId, exactId, "%${lowered}%".toString(), "%${lowered}%".toString(),
                               likePattern, likePattern, likePattern, likePattern, likePattern, likePattern])
            } else {
                conditions << '''(CAST(c.id AS CHAR) LIKE ? OR CAST(COALESCE(c.booking_id, '') AS CHAR) LIKE ?
                    OR LOWER(COALESCE(u.full_name, '')) LIKE ?
                    OR LOWER(COALESCE(u.email, '')) LIKE ?
                    OR LOWER(COALESCE(p.name, '')) LIKE ?
                    OR LOWER(COALESCE(c.content, '')) LIKE ?
                    OR LOWER(COALESCE(c.admin_response, '')) LIKE ?
                    OR LOWER(COALESCE(c.status, '')) LIKE ?)'''
                values.addAll([likePattern, likePattern, likePattern, likePattern, likePattern, likePattern, likePattern, likePattern])
            }
        }

        String fromTables = '''complaints c
            JOIN user_profiles u ON u.id = c.customer_profile_id
            JOIN providers p ON p.id = c.provider_id'''
        String whereSql = conditions.isEmpty() ? '' : (' WHERE ' + conditions.join(' AND '))

        Map globalRow = sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN c.status = 'OPEN' THEN 1 ELSE 0 END), 0) AS open_count,
                   COALESCE(SUM(CASE WHEN c.status = 'IN_PROGRESS' THEN 1 ELSE 0 END), 0) AS in_progress_count,
                   COALESCE(SUM(CASE WHEN c.status = 'RESOLVED' THEN 1 ELSE 0 END), 0) AS resolved_count,
                   COALESCE(SUM(CASE WHEN c.status = 'REJECTED' THEN 1 ELSE 0 END), 0) AS rejected_count
            FROM ${fromTables}
        """.toString())

        Map filteredRow = conditions.isEmpty() ? globalRow : sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN c.status = 'OPEN' THEN 1 ELSE 0 END), 0) AS open_count,
                   COALESCE(SUM(CASE WHEN c.status = 'IN_PROGRESS' THEN 1 ELSE 0 END), 0) AS in_progress_count,
                   COALESCE(SUM(CASE WHEN c.status = 'RESOLVED' THEN 1 ELSE 0 END), 0) AS resolved_count,
                   COALESCE(SUM(CASE WHEN c.status = 'REJECTED' THEN 1 ELSE 0 END), 0) AS rejected_count
            FROM ${fromTables}${whereSql}
        """.toString(), values)

        long total = (filteredRow?.total ?: 0) as long
        long scopeTotal = (globalRow?.total ?: 0) as long
        int requestedPage = Math.max(integerQuery('p', integerQuery('page', 0)), 0)
        int count = Math.min(Math.max(integerQuery('c', integerQuery('size', 15)), 1), 500)
        int totalPages = total > 0 ? (int) Math.ceil((total as double) / count) : 1
        int effectivePage = total > 0 ? Math.min(requestedPage, totalPages - 1) : 0
        int offset = effectivePage * count

        List rowParams = new ArrayList(values)
        String orderSql = 'ORDER BY c.id DESC'
        if (prioritizedExactId != null) {
            orderSql = 'ORDER BY (c.id = ?) DESC, c.id DESC'
            rowParams << prioritizedExactId
        }
        rowParams << count
        rowParams << offset

        List rows = sql.rows("""
            SELECT c.*, u.full_name AS customer_name, u.email AS customer_email, p.name AS provider_name
            FROM ${fromTables}${whereSql}
            ${orderSql}
            LIMIT ? OFFSET ?
        """.toString(), rowParams)

        return [
                page      : effectivePage,
                count     : count,
                total     : total,
                scopeTotal: scopeTotal,
                totalPages: totalPages,
                from      : total > 0 ? (offset + 1) : 0,
                to        : total > 0 ? (offset + rows.size()) : 0,
                filtered  : !conditions.isEmpty(),
                stats     : [
                        total           : total,
                        scopeTotal      : scopeTotal,
                        open            : (filteredRow?.open_count ?: 0) as long,
                        inProgress      : (filteredRow?.in_progress_count ?: 0) as long,
                        resolved        : (filteredRow?.resolved_count ?: 0) as long,
                        rejected        : (filteredRow?.rejected_count ?: 0) as long,
                        globalTotal     : scopeTotal,
                        globalOpen      : (globalRow?.open_count ?: 0) as long,
                        globalInProgress: (globalRow?.in_progress_count ?: 0) as long,
                        globalResolved  : (globalRow?.resolved_count ?: 0) as long,
                        globalRejected  : (globalRow?.rejected_count ?: 0) as long
                ],
                data      : rows
        ]
    }

    /**
     * Back-office financial operations.  This stays in the Bonita extension so
     * the current Bonita session (and its ADMIN role) remains the authority for
     * every operation; no browser supplied profile id is trusted.
     */
    private Object handleFinance(String method) {
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')

        switch (method) {
            case 'GET':
                return financeOverview(query('type'), query('status'), query('from'), query('to'))
            case 'PUT':
                return decideWithdrawal(profile, requestBody())
            case 'POST':
                return resolveDispute(profile, requestBody())
            default:
                throw new ApiException(405, "Method ${method} is not allowed for finance")
        }
    }

    /**
     * Session-verified Admin adapter for private dispute support correspondence.
     * Supports:
     *  - GET  ?mode=threads : paginated independent (complaint_id, audience) threads
     *  - GET  ?mode=thread&id={complaintId}&audience={CUSTOMER|PROVIDER} (or &bookingId={bookingId})
     *  - GET  ?mode=detail&id={complaintId}
     *  - GET  ?mode=attachment&id={attachmentId}[&audience={CUSTOMER|PROVIDER}]
     *  - POST ?mode=message&id={complaintId}
     *  - POST ?mode=read&id={complaintId}
     */
    private Object handleDisputeEvidence(String method) {
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')

        String mode = (query('mode') ?: 'detail').trim().toLowerCase()
        if (mode == 'threads') {
            if (method != 'GET') throw new ApiException(405, 'Method is not allowed for dispute threads')
            return listDisputeThreads(profile)
        }
        if (mode == 'thread') {
            if (method != 'GET') throw new ApiException(405, 'Method is not allowed for dispute thread detail')
            return getDisputeThread(profile)
        }
        if (mode == 'read') {
            if (method != 'POST') throw new ApiException(405, 'Method is not allowed for dispute read state')
            return markDisputeThreadRead(profile)
        }

        Long id = asLong(query('id'), 'id')
        if (id <= 0 || !(mode in ['detail', 'attachment', 'message']) || (mode == 'message' ? method != 'POST' : method != 'GET')) {
            throw new ApiException(400, 'Invalid dispute request')
        }

        Map parsedBody = method == 'POST' ? requestBody() : [:]
        String requestedAudience = query('audience')?.trim()?.toUpperCase()

        String token = System.getenv('PAWCARE_DISPUTE_BRIDGE_TOKEN') ?: ''
        String base = System.getenv('PAWCARE_DISPUTE_BRIDGE_URL') ?: 'http://127.0.0.1:8081'
        if (token.length() >= 32) {
            if (mode == 'attachment' && requestedAudience) {
                verifyDisputeAttachmentAudience(id, requestedAudience)
            }
            String suffix = mode == 'attachment' ? "/attachments/${id}" : "/${id}" + (mode == 'message' ? '/messages' : '')
            java.net.HttpURLConnection conn = null
            try {
                conn = (java.net.HttpURLConnection) new URL(base.replaceAll('/+$', '') + '/api/v1/internal/bonita-disputes' + suffix).openConnection()
                conn.requestMethod = method
                conn.connectTimeout = 5000
                conn.readTimeout = 15000
                conn.setRequestProperty('X-Pawcare-Dispute-Token', token)
                conn.setRequestProperty('X-Pawcare-Admin-Id', String.valueOf(profile.id))
                conn.setRequestProperty('Accept', 'application/json')
                if (method == 'POST') {
                    conn.doOutput = true
                    conn.setRequestProperty('Content-Type', 'application/json')
                    byte[] data = JsonOutput.toJson(parsedBody).getBytes('UTF-8')
                    if (data.length > 9 * 1024 * 1024) throw new ApiException(413, 'Request too large')
                    conn.outputStream.withCloseable { it.write(data) }
                }
                int status = conn.responseCode
                if (status < 200 || status >= 300) {
                    String errMsg = 'Không thể xử lý hồ sơ tranh chấp'
                    try {
                        if (conn.errorStream != null) {
                            Object errJson = new JsonSlurper().parse(conn.errorStream, 'UTF-8')
                            if (errJson instanceof Map && (errJson.error || errJson.message)) {
                                errMsg = (errJson.error ?: errJson.message).toString()
                            }
                        }
                    } catch (Exception ignored) {}
                    throw new ApiException(status >= 400 && status < 500 ? status : 502, errMsg)
                }
                Object result = new JsonSlurper().parse(conn.inputStream, 'UTF-8')
                if (!(result instanceof Map)) throw new ApiException(502, 'Invalid dispute bridge response')
                return result as Map
            } catch (ApiException e) {
                throw e
            } catch (Exception ignored) {
                throw new ApiException(502, 'Không thể kết nối dịch vụ tranh chấp')
            } finally {
                if (conn != null) conn.disconnect()
            }
        }

        if (mode == 'detail') {
            return getDisputeDetailLocal(profile, id)
        }
        if (mode == 'attachment') {
            return getDisputeAttachmentLocal(profile, id, requestedAudience)
        }
        return sendDisputeMessageLocal(profile, id, parsedBody)
    }

    private static boolean truthy(Object val) {
        if (val == null) return false
        if (val instanceof Boolean) return val as boolean
        if (val instanceof Number) return (val as Number).intValue() > 0
        String s = val.toString().trim().toLowerCase()
        return s == 'true' || s == '1' || s == 'yes'
    }

    private String normalizeDisputeAudience(String raw, boolean allowBoth = false) {
        String val = raw?.trim()?.toUpperCase()
        List<String> allowed = allowBoth ? ['CUSTOMER', 'PROVIDER', 'BOTH'] : ['CUSTOMER', 'PROVIDER']
        if (!(val in allowed)) {
            throw new ApiException(400, 'Đối tượng luồng hội thoại không hợp lệ')
        }
        return val
    }

    private Map listDisputeThreads(Map profile) {
        int safePage = Math.max(integerQuery('page', 0), 0)
        int safeSize = Math.min(Math.max(integerQuery('size', 20), 1), 100)
        String audienceFilter = query('audience')?.trim()?.toUpperCase()
        if (audienceFilter && !(audienceFilter in ['CUSTOMER', 'PROVIDER'])) {
            throw new ApiException(400, 'audience must be CUSTOMER or PROVIDER')
        }
        String statusFilter = query('status')?.trim()?.toUpperCase()
        if (statusFilter && !(statusFilter in ['OPEN', 'IN_PROGRESS', 'RESOLVED', 'REJECTED', 'DISPUTED'])) {
            throw new ApiException(400, 'Invalid dispute status filter')
        }
        boolean unreadOnly = query('unreadOnly')?.trim()?.equalsIgnoreCase('true')
        String rawQuery = query('q')?.trim()
        String complaintIdParam = query('complaintId')?.trim()
        String bookingIdParam = query('bookingId')?.trim()

        String baseCte = '''
            FROM (
                SELECT
                    c.id AS complaint_id,
                    c.booking_id,
                    stream.audience,
                    CASE WHEN stream.audience = 'CUSTOMER' THEN customer.full_name ELSE p.name END AS contact_name,
                    CASE WHEN stream.audience = 'CUSTOMER' THEN customer.id ELSE p.owner_profile_id END AS contact_profile_id,
                    CASE WHEN stream.audience = 'CUSTOMER' THEN customer.email ELSE COALESCE(p.email, provider_owner.email) END AS contact_email,
                    CASE WHEN stream.audience = 'CUSTOMER' THEN customer.phone ELSE COALESCE(p.phone, provider_owner.phone) END AS contact_phone,
                    customer.full_name AS customer_name,
                    p.name AS provider_name,
                    provider_owner.full_name AS provider_owner_name,
                    b.status AS booking_status,
                    c.status AS complaint_status,
                    c.content AS complaint_content,
                    b.estimated_price,
                    COALESCE(pd.amount, 0) AS escrow_amount,
                    pd.status AS escrow_status,
                    DATE_FORMAT(c.created_at, '%Y-%m-%dT%H:%i:%s') AS complaint_created_at,
                    c.created_at AS raw_complaint_created_at,
                    latest.id AS last_message_id,
                    latest.content AS last_message_content,
                    latest.sender_role AS last_message_sender_role,
                    latest.message_type AS last_message_type,
                    DATE_FORMAT(latest.created_at, '%Y-%m-%dT%H:%i:%s') AS last_message_at,
                    COALESCE(latest.created_at, c.created_at) AS sort_time,
                    COALESCE(msg_stats.message_count, 0) AS message_count,
                    COALESCE(unread_stats.unread_count, 0) AS unread_count,
                    COALESCE(rs.awaiting_response, 0) AS awaiting_response
                FROM complaints c
                JOIN bookings b ON b.id = c.booking_id
                JOIN user_profiles customer ON customer.id = c.customer_profile_id
                JOIN providers p ON p.id = c.provider_id
                LEFT JOIN user_profiles provider_owner ON provider_owner.id = p.owner_profile_id
                LEFT JOIN payment_deposits pd ON pd.booking_id = b.id
                CROSS JOIN (
                    SELECT 'CUSTOMER' AS audience
                    UNION ALL
                    SELECT 'PROVIDER' AS audience
                ) stream
                LEFT JOIN dispute_messages latest ON latest.id = (
                    SELECT dm.id FROM dispute_messages dm
                    WHERE dm.complaint_id = c.id AND dm.audience = stream.audience
                    ORDER BY dm.id DESC LIMIT 1
                )
                LEFT JOIN (
                    SELECT dm.complaint_id, dm.audience, COUNT(*) AS message_count
                    FROM dispute_messages dm
                    GROUP BY dm.complaint_id, dm.audience
                ) msg_stats ON msg_stats.complaint_id = c.id AND msg_stats.audience = stream.audience
                LEFT JOIN (
                    SELECT dm.complaint_id, dm.audience, COUNT(*) AS unread_count
                    FROM dispute_messages dm
                    JOIN notifications n
                      ON n.recipient_profile_id = ?
                     AND n.reference_type = 'COMPLAINT'
                     AND n.reference_id = dm.complaint_id
                     AND n.dedupe_key = CONCAT('dispute-message:', dm.id)
                     AND n.is_read = 0
                    WHERE dm.sender_role <> 'ADMIN'
                    GROUP BY dm.complaint_id, dm.audience
                ) unread_stats ON unread_stats.complaint_id = c.id AND unread_stats.audience = stream.audience
                LEFT JOIN dispute_response_state rs ON rs.complaint_id = c.id AND rs.audience = stream.audience
            ) t
        '''

        List where = ['1=1']
        List filterArgs = []
        if (audienceFilter) {
            where << 't.audience = ?'
            filterArgs << audienceFilter
        }
        if (statusFilter) {
            if (statusFilter == 'DISPUTED') {
                where << "t.booking_status = 'DISPUTED'"
            } else {
                where << 't.complaint_status = ?'
                filterArgs << statusFilter
            }
        }
        if (unreadOnly) {
            where << 't.unread_count > 0'
        }
        if (complaintIdParam) {
            where << 't.complaint_id = ?'
            filterArgs << asLong(complaintIdParam, 'complaintId')
        }
        if (bookingIdParam) {
            where << 't.booking_id = ?'
            filterArgs << asLong(bookingIdParam, 'bookingId')
        }
        if (rawQuery) {
            String cleanedId = rawQuery.startsWith('#') ? rawQuery.substring(1).trim() : rawQuery
            String likeTerm = '%' + rawQuery.toLowerCase() + '%'
            if (cleanedId.isNumber()) {
                Long numId = cleanedId as Long
                where << '(LOWER(t.contact_name) LIKE ? OR t.booking_id = ? OR t.complaint_id = ? OR CAST(t.booking_id AS CHAR) LIKE ? OR CAST(t.complaint_id AS CHAR) LIKE ?)'
                filterArgs.addAll([likeTerm, numId, numId, '%' + cleanedId + '%', '%' + cleanedId + '%'])
            } else {
                where << '(LOWER(t.contact_name) LIKE ? OR CAST(t.booking_id AS CHAR) LIKE ? OR CAST(t.complaint_id AS CHAR) LIKE ?)'
                filterArgs.addAll([likeTerm, likeTerm, likeTerm])
            }
        }

        String whereClause = ' WHERE ' + where.join(' AND ')
        List countArgs = [profile.id] + filterArgs
        Long total = (sql.firstRow('SELECT COUNT(*) AS total ' + baseCte + whereClause, countArgs)?.total ?: 0L) as Long

        List queryArgs = [profile.id] + filterArgs + [safeSize, safePage * safeSize]
        List rows = sql.rows('''
            SELECT
                CONCAT(t.complaint_id, ':', t.audience) AS threadKey,
                t.complaint_id AS complaintId,
                t.booking_id AS bookingId,
                t.audience,
                t.audience AS contactRole,
                t.contact_name AS contactName,
                t.contact_profile_id AS contactProfileId,
                t.contact_email AS contactEmail,
                t.contact_phone AS contactPhone,
                t.customer_name AS customerName,
                t.provider_name AS providerName,
                t.provider_owner_name AS providerOwnerName,
                t.booking_status AS bookingStatus,
                t.complaint_status AS complaintStatus,
                t.escrow_amount AS escrowAmount,
                t.escrow_status AS escrowStatus,
                t.estimated_price AS estimatedPrice,
                t.last_message_id AS lastMessageId,
                t.last_message_content AS lastMessageContent,
                t.last_message_sender_role AS lastMessageSenderRole,
                t.last_message_type AS lastMessageType,
                t.last_message_at AS lastMessageAt,
                t.complaint_created_at AS createdAt,
                t.message_count AS messageCount,
                t.unread_count AS unreadCount,
                t.awaiting_response AS awaitingResponse
        ''' + baseCte + whereClause + ' ORDER BY t.sort_time DESC, t.complaint_id DESC, FIELD(t.audience, \'CUSTOMER\', \'PROVIDER\') ASC LIMIT ? OFFSET ?', queryArgs)

        Map summary = sql.firstRow('''
            SELECT
                COUNT(*) AS totalThreads,
                COALESCE(SUM(t.audience = 'CUSTOMER'), 0) AS customerThreads,
                COALESCE(SUM(t.audience = 'PROVIDER'), 0) AS providerThreads,
                COALESCE(SUM(t.unread_count > 0), 0) AS unreadThreads,
                COALESCE(SUM(t.unread_count), 0) AS totalUnreadMessages,
                COALESCE(SUM(t.complaint_status IN ('OPEN', 'IN_PROGRESS')), 0) AS openThreads
        ''' + baseCte, [profile.id]) ?: [:]

        return [
                items        : rows.collect { Map r ->
                    Map out = new LinkedHashMap(r)
                    out.awaitingResponse = truthy(out.get('awaitingResponse'))
                    out.unreadCount = ((out.get('unreadCount') ?: 0) as Number).longValue()
                    out.messageCount = ((out.get('messageCount') ?: 0) as Number).longValue()
                    out
                },
                page         : safePage,
                size         : safeSize,
                totalElements: total,
                totalPages   : total ? Math.ceil((total as double) / safeSize) as long : 0L,
                summary      : [
                        totalThreads       : (summary.totalThreads ?: 0) as long,
                        customerThreads    : (summary.customerThreads ?: 0) as long,
                        providerThreads    : (summary.providerThreads ?: 0) as long,
                        unreadThreads      : (summary.unreadThreads ?: 0) as long,
                        totalUnreadMessages: (summary.totalUnreadMessages ?: 0) as long,
                        openThreads        : (summary.openThreads ?: 0) as long
                ]
        ]
    }

    private Map loadDisputeHeader(Long complaintId) {
        Map row = sql.firstRow('''
            SELECT
                c.id AS complaint_id,
                c.booking_id,
                c.customer_profile_id,
                c.provider_id,
                c.content,
                c.status AS complaint_status,
                c.admin_response,
                DATE_FORMAT(c.created_at, '%Y-%m-%dT%H:%i:%s') AS created_at,
                DATE_FORMAT(c.resolved_at, '%Y-%m-%dT%H:%i:%s') AS resolved_at,
                b.status AS booking_status,
                b.estimated_price,
                customer.full_name AS customer_name,
                customer.email AS customer_email,
                customer.phone AS customer_phone,
                p.name AS provider_name,
                p.owner_profile_id AS provider_profile_id,
                COALESCE(p.email, provider_owner.email) AS provider_email,
                COALESCE(p.phone, provider_owner.phone) AS provider_phone,
                provider_owner.full_name AS provider_owner_name,
                COALESCE(pd.amount, 0) AS escrow_amount,
                pd.status AS escrow_status
            FROM complaints c
            JOIN bookings b ON b.id = c.booking_id
            JOIN user_profiles customer ON customer.id = c.customer_profile_id
            JOIN providers p ON p.id = c.provider_id
            LEFT JOIN user_profiles provider_owner ON provider_owner.id = p.owner_profile_id
            LEFT JOIN payment_deposits pd ON pd.booking_id = b.id
            WHERE c.id = ?
        ''', [complaintId])
        if (row == null) {
            throw new ApiException(404, 'Không tìm thấy hồ sơ tranh chấp')
        }
        return new LinkedHashMap(row)
    }

    private Map getDisputeThread(Map profile) {
        String audience = normalizeDisputeAudience(query('audience'), false)
        Long complaintId = null
        String idParam = query('id')?.trim()
        String bookingIdParam = query('bookingId')?.trim()
        if (idParam) {
            complaintId = asLong(idParam, 'id')
        } else if (bookingIdParam) {
            Long bookingId = asLong(bookingIdParam, 'bookingId')
            Map latestComplaint = sql.firstRow('SELECT id FROM complaints WHERE booking_id = ? ORDER BY id DESC LIMIT 1', [bookingId])
            if (latestComplaint == null) {
                throw new ApiException(404, 'Booking #' + bookingId + ' hiện chưa có hồ sơ tranh chấp')
            }
            complaintId = latestComplaint.id as Long
        } else {
            throw new ApiException(400, 'Cần cung cấp mã tranh chấp hoặc mã booking')
        }

        Map c = loadDisputeHeader(complaintId)
        List messages = sql.rows('''
            SELECT
                m.id,
                m.sender_profile_id AS senderProfileId,
                m.sender_role AS senderRole,
                u.full_name AS senderName,
                m.audience,
                m.message_type AS messageType,
                m.content,
                DATE_FORMAT(m.created_at, '%Y-%m-%dT%H:%i:%s') AS createdAt
            FROM dispute_messages m
            LEFT JOIN user_profiles u ON u.id = m.sender_profile_id
            WHERE m.complaint_id = ? AND m.audience = ?
            ORDER BY m.id ASC
        ''', [complaintId, audience])

        messages.each { Map m ->
            m.attachments = sql.rows('''
                SELECT id, filename, media_type AS mediaType, byte_size AS byteSize
                FROM dispute_attachments
                WHERE message_id = ?
                ORDER BY id ASC
            ''', [m.id])
        }

        Map rs = sql.firstRow('SELECT awaiting_response FROM dispute_response_state WHERE complaint_id = ? AND audience = ?', [complaintId, audience])
        Long unreadCount = (sql.firstRow('''
            SELECT COUNT(*) AS cnt
            FROM dispute_messages dm
            JOIN notifications n
              ON n.recipient_profile_id = ?
             AND n.reference_type = 'COMPLAINT'
             AND n.reference_id = dm.complaint_id
             AND n.dedupe_key = CONCAT('dispute-message:', dm.id)
             AND n.is_read = 0
            WHERE dm.complaint_id = ? AND dm.audience = ? AND dm.sender_role <> 'ADMIN'
        ''', [profile.id, complaintId, audience])?.cnt ?: 0L) as Long

        recordConversationAudit(profile.id as Long, 'DISPUTE_EVIDENCE_VIEWED', 'COMPLAINT', complaintId, "audience=${audience}")

        boolean isCustomer = audience == 'CUSTOMER'
        return [
                threadKey        : "${complaintId}:${audience}",
                id               : complaintId,
                complaintId      : complaintId,
                bookingId        : c['booking_id'],
                audience         : audience,
                contactRole      : audience,
                contactName      : isCustomer ? c['customer_name'] : c['provider_name'],
                contactProfileId : isCustomer ? c['customer_profile_id'] : c['provider_profile_id'],
                contactEmail     : isCustomer ? c['customer_email'] : c['provider_email'],
                contactPhone     : isCustomer ? c['customer_phone'] : c['provider_phone'],
                customerName     : c['customer_name'],
                providerName     : c['provider_name'],
                providerOwnerName: c['provider_owner_name'],
                bookingStatus    : c['booking_status'],
                status           : c['complaint_status'],
                complaintStatus  : c['complaint_status'],
                escrowAmount     : c['escrow_amount'],
                escrowStatus     : c['escrow_status'],
                estimatedPrice   : c['estimated_price'],
                content          : c['content'],
                adminResponse    : c['admin_response'],
                createdAt        : c['created_at'],
                resolvedAt       : c['resolved_at'],
                awaitingResponse : rs != null && truthy(rs.get('awaiting_response')),
                unreadCount      : unreadCount,
                messages         : messages
        ]
    }

    private Map markDisputeThreadRead(Map profile) {
        Long complaintId = asLong(query('id'), 'id')
        Map body = requestBody()
        String audience = normalizeDisputeAudience((body.audience ?: query('audience'))?.toString(), false)
        loadDisputeHeader(complaintId)
        int updated = sql.executeUpdate('''
            UPDATE notifications n
            JOIN dispute_messages dm
              ON n.reference_type = 'COMPLAINT'
             AND n.reference_id = dm.complaint_id
             AND n.dedupe_key = CONCAT('dispute-message:', dm.id)
            SET n.is_read = 1, n.read_at = CURRENT_TIMESTAMP
            WHERE n.recipient_profile_id = ?
              AND n.is_read = 0
              AND dm.complaint_id = ?
              AND dm.audience = ?
              AND dm.sender_role <> 'ADMIN'
        ''', [profile.id, complaintId, audience])
        return [
                success        : true,
                complaintId    : complaintId,
                audience       : audience,
                markedReadCount: updated,
                unreadCount    : 0L
        ]
    }

    private Map getDisputeDetailLocal(Map profile, Long complaintId) {
        Map c = loadDisputeHeader(complaintId)
        List messages = sql.rows('''
            SELECT
                m.id,
                m.sender_profile_id AS senderProfileId,
                m.sender_role AS senderRole,
                u.full_name AS senderName,
                m.audience,
                m.message_type AS messageType,
                m.content,
                DATE_FORMAT(m.created_at, '%Y-%m-%dT%H:%i:%s') AS createdAt
            FROM dispute_messages m
            LEFT JOIN user_profiles u ON u.id = m.sender_profile_id
            WHERE m.complaint_id = ?
            ORDER BY m.id ASC
        ''', [complaintId])
        messages.each { Map m ->
            m.attachments = sql.rows('''
                SELECT id, filename, media_type AS mediaType, byte_size AS byteSize
                FROM dispute_attachments
                WHERE message_id = ?
                ORDER BY id ASC
            ''', [m.id])
        }
        List states = sql.rows('''
            SELECT audience, awaiting_response AS awaitingResponse
            FROM dispute_response_state
            WHERE complaint_id = ?
        ''', [complaintId]).collect { Map s ->
            [audience: s.get('audience'), awaitingResponse: truthy(s.get('awaitingResponse'))]
        }
        recordConversationAudit(profile.id as Long, 'DISPUTE_EVIDENCE_VIEWED', 'COMPLAINT', complaintId, 'mode=detail')
        return [
                id            : complaintId,
                bookingId     : c.booking_id,
                status        : c.complaint_status,
                createdAt     : c.created_at,
                content       : c.content,
                messages      : messages,
                responseStates: states
        ]
    }

    private void verifyDisputeAttachmentAudience(Long attachmentId, String expectedAudience) {
        String normalized = normalizeDisputeAudience(expectedAudience, false)
        Map row = sql.firstRow('''
            SELECT m.audience
            FROM dispute_attachments a
            JOIN dispute_messages m ON m.id = a.message_id
            WHERE a.id = ?
        ''', [attachmentId])
        if (row == null) throw new ApiException(404, 'Không tìm thấy tệp')
        if (row.audience?.toString()?.toUpperCase() != normalized) {
            throw new ApiException(403, 'Tệp đính kèm không thuộc luồng hội thoại này')
        }
    }

    private Map getDisputeAttachmentLocal(Map profile, Long attachmentId, String expectedAudience = null) {
        Map row = sql.firstRow('''
            SELECT a.filename, a.media_type, a.content, m.audience, m.complaint_id
            FROM dispute_attachments a
            JOIN dispute_messages m ON m.id = a.message_id
            WHERE a.id = ?
        ''', [attachmentId])
        if (row == null) throw new ApiException(404, 'Không tìm thấy tệp')
        loadDisputeHeader(row.complaint_id as Long)
        if (expectedAudience) {
            String normalized = normalizeDisputeAudience(expectedAudience, false)
            if (row.audience?.toString()?.toUpperCase() != normalized) {
                throw new ApiException(403, 'Tệp đính kèm không thuộc luồng hội thoại này')
            }
        }
        recordConversationAudit(profile.id as Long, 'DISPUTE_ATTACHMENT_VIEWED', 'DISPUTE_ATTACHMENT', attachmentId, "complaintId=${row.complaint_id}")
        byte[] bytes = row.content as byte[]
        return [
                filename : String.valueOf(row.filename),
                mediaType: String.valueOf(row.media_type),
                data     : Base64.encoder.encodeToString(bytes)
        ]
    }

    private Map sendDisputeMessageLocal(Map profile, Long complaintId, Map body) {
        Map c = loadDisputeHeader(complaintId)
        String complaintStatus = String.valueOf(c.complaint_status ?: '').toUpperCase()
        if (!(complaintStatus in ['OPEN', 'IN_PROGRESS'])) {
            throw new ApiException(409, 'Hồ sơ đã đóng')
        }
        String content = body.content == null ? '' : body.content.toString().trim()
        String key = body.clientMessageId == null ? '' : body.clientMessageId.toString().trim()
        if (!content || content.length() > 5000 || !key || key.length() > 80) {
            throw new ApiException(400, 'Nội dung hoặc mã gửi không hợp lệ')
        }
        String type = (body.messageType == null ? 'MESSAGE' : body.messageType.toString().trim()).toUpperCase()
        if (!(type in ['MESSAGE', 'REQUEST'])) {
            throw new ApiException(400, 'Loại tin không hợp lệ')
        }
        String target = normalizeDisputeAudience(body.audience?.toString(), true)
        List<Map> files = parseDisputeAttachmentFiles(body.attachments)
        String filesDigestStr = files.collect { Map f ->
            "${f.filename}:${sha256Hex(Base64.encoder.encodeToString(f.bytes as byte[]))};"
        }.join('')
        String digest = sha256Hex("${content}\n${type}\n${target}\n${filesDigestStr}")
        List<String> targets = target == 'BOTH' ? ['CUSTOMER', 'PROVIDER'] : [target]

        Map txResult = [:]
        sql.withTransaction {
            List<Long> ids = []
            boolean replay = true
            for (String recipient : targets) {
                Map existing = sql.firstRow('''
                    SELECT id, payload_hash
                    FROM dispute_messages
                    WHERE complaint_id = ? AND sender_profile_id = ? AND client_message_id = ? AND audience = ?
                ''', [complaintId, profile.id, key, recipient])
                if (existing != null) {
                    if (String.valueOf(existing.payload_hash) != digest) {
                        throw new ApiException(409, 'Mã gửi đã được sử dụng cho nội dung khác')
                    }
                    ids << (existing.id as Long)
                    continue
                }
                List inserted
                try {
                    inserted = sql.executeInsert('''
                        INSERT INTO dispute_messages
                            (complaint_id, sender_profile_id, sender_role, audience, message_type, content, client_message_id, payload_hash)
                        VALUES (?, ?, 'ADMIN', ?, ?, ?, ?, ?)
                    ''', [complaintId, profile.id, recipient, type, content, key, digest])
                } catch (java.sql.SQLIntegrityConstraintViolationException ignored) {
                    throw new ApiException(409, 'Tin nhắn đang được xử lý, vui lòng thử lại')
                }
                Long mid = inserted[0][0] as Long
                ids << mid
                replay = false
                for (Map f : files) {
                    byte[] rawBytes = f.bytes as byte[]
                    sql.executeInsert('''
                        INSERT INTO dispute_attachments (message_id, filename, media_type, byte_size, content)
                        VALUES (?, ?, ?, ?, ?)
                    ''', [mid, f.filename, f.mediaType, rawBytes.length, rawBytes])
                }
                boolean awaiting = (type == 'REQUEST')
                sql.executeUpdate('''
                    INSERT INTO dispute_response_state (complaint_id, audience, awaiting_response)
                    VALUES (?, ?, ?)
                    ON DUPLICATE KEY UPDATE awaiting_response = VALUES(awaiting_response)
                ''', [complaintId, recipient, awaiting ? 1 : 0])

                Long recipientProfileId = (recipient == 'CUSTOMER' ? c.customer_profile_id : c.provider_profile_id) as Long
                if (recipientProfileId != null) {
                    String dedupeKey = "dispute-message:${mid}"
                    if (sql.firstRow('SELECT id FROM notifications WHERE recipient_profile_id = ? AND dedupe_key = ?', [recipientProfileId, dedupeKey]) == null) {
                        sql.executeInsert('''
                            INSERT INTO notifications (recipient_profile_id, title, content, notification_type, reference_type, reference_id, dedupe_key)
                            VALUES (?, 'Cập nhật tranh chấp', 'Admin đã gửi cập nhật về hồ sơ tranh chấp.', 'DISPUTE', 'COMPLAINT', ?, ?)
                        ''', [recipientProfileId, complaintId, dedupeKey])
                    }
                }
                recordConversationAudit(profile.id as Long, 'DISPUTE_MESSAGE_SENT', 'COMPLAINT', complaintId,
                        "messageId=${mid};audience=${recipient};type=${type}")
            }
            txResult = [ids: ids, idempotent: replay]
        }
        return txResult
    }

    private List<Map> parseDisputeAttachmentFiles(Object value) {
        if (value == null) return []
        if (!(value instanceof List) || (value as List).size() > 3) {
            throw new ApiException(400, 'Tối đa 3 tệp mỗi tin nhắn')
        }
        int maxFileBytes = 2 * 1024 * 1024
        List<Map> result = []
        for (Object item : (value as List)) {
            if (!(item instanceof Map)) throw new ApiException(400, 'Tệp không hợp lệ')
            Map m = item as Map
            String name = m.filename == null ? '' : m.filename.toString().trim()
            String encoded = m.data == null ? '' : m.data.toString().trim()
            if (!name || name.length() > 200 || name.contains('/') || name.contains('\\') ||
                    name.chars().anyMatch { int ch -> Character.isISOControl(ch) } ||
                    encoded.length() > (((maxFileBytes + 2) / 3) as int) * 4) {
                throw new ApiException(400, 'Tên hoặc kích thước tệp không hợp lệ')
            }
            byte[] bytes
            try {
                bytes = Base64.decoder.decode(encoded)
            } catch (IllegalArgumentException ignored) {
                throw new ApiException(400, 'Dữ liệu tệp không hợp lệ')
            }
            if (bytes.length == 0 || bytes.length > maxFileBytes) {
                throw new ApiException(400, 'Tệp vượt giới hạn 2 MiB')
            }
            String mime = detectDisputeMime(bytes)
            result << [filename: name, mediaType: mime, bytes: bytes]
        }
        return result
    }

    private String detectDisputeMime(byte[] b) {
        if (b.length >= 8 &&
                b[0] == (byte) 0x89 && b[1] == (byte) 0x50 && b[2] == (byte) 0x4E && b[3] == (byte) 0x47 &&
                b[4] == (byte) 0x0D && b[5] == (byte) 0x0A && b[6] == (byte) 0x1A && b[7] == (byte) 0x0A) {
            return validateDisputeImage(b, 'image/png')
        }
        if (b.length >= 4 &&
                b[0] == (byte) 0xFF && b[1] == (byte) 0xD8 && b[2] == (byte) 0xFF &&
                b[b.length - 2] == (byte) 0xFF && b[b.length - 1] == (byte) 0xD9) {
            return validateDisputeImage(b, 'image/jpeg')
        }
        if (b.length >= 10 &&
                new String(b, 0, 5, java.nio.charset.StandardCharsets.US_ASCII) == '%PDF-' &&
                new String(b, Math.max(0, b.length - 1024), Math.min(b.length, 1024), java.nio.charset.StandardCharsets.ISO_8859_1).contains('%%EOF')) {
            return 'application/pdf'
        }
        throw new ApiException(400, 'Chỉ chấp nhận PNG, JPEG hoặc PDF hợp lệ')
    }

    private String validateDisputeImage(byte[] bytes, String mime) {
        def input = null
        try {
            input = javax.imageio.ImageIO.createImageInputStream(new ByteArrayInputStream(bytes))
            def readers = javax.imageio.ImageIO.getImageReaders(input)
            if (!readers.hasNext()) throw new ApiException(400, 'Ảnh không hợp lệ')
            def reader = readers.next()
            try {
                reader.setInput(input, true, true)
                int w = reader.getWidth(0)
                int h = reader.getHeight(0)
                if (w <= 0 || h <= 0 || ((w as long) * (h as long)) > 25000000L) {
                    throw new ApiException(400, 'Kích thước ảnh không hợp lệ')
                }
                if (reader.read(0) == null) throw new ApiException(400, 'Ảnh không hợp lệ')
            } finally {
                reader.dispose()
            }
            return mime
        } catch (ApiException e) {
            throw e
        } catch (Exception ignored) {
            throw new ApiException(400, 'Ảnh không hợp lệ')
        } finally {
            if (input != null) {
                try { input.close() } catch (Exception ignored) {}
            }
        }
    }

    private String sha256Hex(String value) {
        byte[] digest = java.security.MessageDigest.getInstance('SHA-256')
                .digest(value.getBytes(java.nio.charset.StandardCharsets.UTF_8))
        return digest.encodeHex().toString()
    }

    /**
     * Bonita-session adapter for the Public API's intentionally narrow chat
     * moderation contract. It never lists arbitrary conversations and it never
     * returns message content unless the caller selected a reported conversation.
     */
    private Object handleConversationReports(String method) {
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')

        switch (method) {
            case 'GET':
                return listConversationReports(query('status'), integerQuery('page', 0), integerQuery('size', 20))
            case 'PUT':
                return updateConversationReport(profile, requestBody())
            default:
                throw new ApiException(405, "Method ${method} is not allowed for conversation reports")
        }
    }

    private Object handleReportedConversationMessages(String method) {
        if (method != 'GET') throw new ApiException(405, "Method ${method} is not allowed for conversation messages")
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')
        Long conversationId = asLong(query('conversation_id'), 'conversation_id')
        if (sql.firstRow('SELECT id FROM conversation_reports WHERE conversation_id = ?', [conversationId]) == null) {
            throw new ApiException(403, 'Conversation is not reported')
        }
        int size = Math.min(Math.max(integerQuery('size', 50), 1), 100)
        List rows = sql.rows('''
            SELECT m.id,m.conversation_id,m.sender_profile_id,m.content,m.recalled_at,
                   DATE_FORMAT(m.sent_at, '%d/%m/%Y %H:%i') AS sent_at,u.full_name AS sender_name
            FROM chat_messages m JOIN user_profiles u ON u.id = m.sender_profile_id
            WHERE m.conversation_id = ? ORDER BY m.id DESC LIMIT ?
        ''', [conversationId, size]).reverse()
        recordConversationAudit(profile.id as Long, 'CONVERSATION_REPORTED_VIEWED', 'CONVERSATION', conversationId,
                "messageCount=${rows.size()}")
        return [success: true, conversation_id: conversationId, messages: rows]
    }

    /** Bonita-session adapter for read-only AI scoring plus audited human review. */
    private Object handleAiRiskScores(String method) {
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')
        switch (method) {
            case 'GET':
                return listAiRiskScores(query('riskLevel'), query('reviewStatus'), query('type'), integerQuery('page', 0), integerQuery('size', 20))
            case 'PUT':
                return reviewAiRiskScore(profile, requestBody())
            default:
                throw new ApiException(405, "Method ${method} is not allowed for AI risk scores")
        }
    }

    private Object handleAiRiskScore(String method) {
        if (method != 'GET') throw new ApiException(405, "Method ${method} is not allowed for AI risk score detail")
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')
        Long id = asLong(query('id'), 'id')
        Map score = sql.firstRow('''SELECT s.id,s.aggregate_type,s.aggregate_id,s.model_name,s.model_version,s.risk_score,s.risk_level,s.confidence,
                   s.explanation_summary,s.feature_snapshot,s.scored_at,s.review_status,s.reviewer_profile_id,s.reviewed_at,s.reviewer_note,
                   CASE WHEN s.aggregate_type='PAYMENT_DEPOSIT' AND deposit.booking_id IS NOT NULL THEN 'BOOKING_ESCROW_PAYMENT'
                        WHEN s.aggregate_type='PAYMENT_DEPOSIT' THEN 'WALLET_TOP_UP' ELSE NULL END AS payment_context,
                   deposit.booking_id AS booking_id,
                   deposit.payment_code AS payment_code,
                   deposit.amount AS deposit_amount,
                   DATE_FORMAT(bk.booking_start, '%d/%m/%Y %H:%i') AS booking_start,
                   bk.status AS booking_status,
                   pr.id AS provider_id,
                   pr.name AS provider_name,
                   reviewer.full_name AS reviewer_name
            FROM ai_risk_scores s
            LEFT JOIN user_profiles reviewer ON reviewer.id=s.reviewer_profile_id
            LEFT JOIN payment_deposits deposit ON s.aggregate_type='PAYMENT_DEPOSIT' AND deposit.id=s.aggregate_id
            LEFT JOIN bookings bk ON bk.id=deposit.booking_id
            LEFT JOIN providers pr ON pr.id=bk.provider_id
            WHERE s.id=?''', [id])
        if (score == null) throw new ApiException(404, 'AI risk score not found')
        return new LinkedHashMap(score)
    }

    private Map listAiRiskScores(String riskLevel, String reviewStatus, String type, int page, int size) {
        int safePage = Math.max(page, 0); int safeSize = Math.min(Math.max(size, 1), 100)
        List where = ['1=1']; List args = []
        if (riskLevel) { String level = riskLevel.toUpperCase(); if (!(level in ['LOW','MEDIUM','HIGH'])) throw new ApiException(400, 'Invalid riskLevel'); where << 's.risk_level=?'; args << level }
        if (reviewStatus) { String status = reviewStatus.toUpperCase(); if (!(status in ['OPEN','REVIEWED','DISMISSED'])) throw new ApiException(400, 'Invalid reviewStatus'); where << 's.review_status=?'; args << status }
        if (type) { where << 's.aggregate_type=?'; args << type.toUpperCase() }
        String rawQuery = query('q')?.trim()
        if (rawQuery) {
            String lowered = rawQuery.toLowerCase()
            String stripped = lowered.replaceAll(/^(pay-#|paw|#)/, '').trim()
            String likePattern = "%${lowered}%".toString()
            if (stripped.isLong()) {
                Long numId = stripped.toLong()
                where << '''(s.id = ? OR s.aggregate_id = ? OR deposit.booking_id = ?
                    OR LOWER(COALESCE(deposit.payment_code, '')) LIKE ?
                    OR LOWER(COALESCE(pr.name, '')) LIKE ?)'''
                args.addAll([numId, numId, numId, likePattern, likePattern])
            } else {
                where << '''(CAST(s.id AS CHAR) LIKE ?
                    OR CAST(s.aggregate_id AS CHAR) LIKE ?
                    OR CAST(COALESCE(deposit.booking_id, '') AS CHAR) LIKE ?
                    OR LOWER(COALESCE(deposit.payment_code, '')) LIKE ?
                    OR LOWER(COALESCE(pr.name, '')) LIKE ?
                    OR LOWER(COALESCE(s.explanation_summary, '')) LIKE ?)'''
                args.addAll([likePattern, likePattern, likePattern, likePattern, likePattern, likePattern])
            }
        }
        String clause = where.join(' AND ')
        String countSql = rawQuery
                ? """SELECT COUNT(*) AS total FROM ai_risk_scores s
                     LEFT JOIN payment_deposits deposit ON s.aggregate_type='PAYMENT_DEPOSIT' AND deposit.id=s.aggregate_id
                     LEFT JOIN bookings bk ON bk.id=deposit.booking_id
                     LEFT JOIN providers pr ON pr.id=bk.provider_id
                     WHERE ${clause}""".toString()
                : "SELECT COUNT(*) AS total FROM ai_risk_scores s WHERE ${clause}".toString()
        Long total = (sql.firstRow(countSql, args)?.total ?: 0L) as Long
        List rows = sql.rows('''SELECT s.id,s.aggregate_type,s.aggregate_id,s.model_name,s.model_version,s.risk_score,s.risk_level,s.confidence,
                   s.explanation_summary,s.scored_at,s.review_status,s.reviewer_profile_id,s.reviewed_at,s.reviewer_note,
                   CASE WHEN s.aggregate_type='PAYMENT_DEPOSIT' AND deposit.booking_id IS NOT NULL THEN 'BOOKING_ESCROW_PAYMENT'
                        WHEN s.aggregate_type='PAYMENT_DEPOSIT' THEN 'WALLET_TOP_UP' ELSE NULL END AS payment_context,
                   deposit.booking_id AS booking_id,
                   deposit.payment_code AS payment_code,
                   deposit.amount AS deposit_amount,
                   DATE_FORMAT(bk.booking_start, '%d/%m/%Y %H:%i') AS booking_start,
                   bk.status AS booking_status,
                   pr.id AS provider_id,
                   pr.name AS provider_name,
                   reviewer.full_name AS reviewer_name
            FROM ai_risk_scores s
            LEFT JOIN user_profiles reviewer ON reviewer.id=s.reviewer_profile_id
            LEFT JOIN payment_deposits deposit ON s.aggregate_type='PAYMENT_DEPOSIT' AND deposit.id=s.aggregate_id
            LEFT JOIN bookings bk ON bk.id=deposit.booking_id
            LEFT JOIN providers pr ON pr.id=bk.provider_id
            WHERE ''' + clause + ' ORDER BY s.scored_at DESC,s.id DESC LIMIT ? OFFSET ?', args + [safeSize, safePage * safeSize])
        Map summary = sql.firstRow('''SELECT COUNT(*) AS total,
                 COALESCE(SUM(review_status='OPEN'),0) AS open_count,
                 COALESCE(SUM(risk_level='HIGH'),0) AS high_count,
                 COALESCE(SUM(review_status IN ('REVIEWED','DISMISSED')),0) AS reviewed_count
                 FROM ai_risk_scores''')
        return [items: rows, page: safePage, size: safeSize, totalElements: total ?: 0L,
                totalPages: total ? Math.ceil((total as double)/safeSize) as long : 0L, summary: summary]
    }

    private Map reviewAiRiskScore(Map profile, Map body) {
        Long id = asLong(body.id, 'id'); String status = requiredText(body.status, 'status').toUpperCase()
        if (!(status in ['OPEN','REVIEWED','DISMISSED'])) throw new ApiException(400, 'Invalid review status')
        String note = body.reviewerNote == null ? null : body.reviewerNote.toString().trim()
        if (note != null && note.length() > 1000) throw new ApiException(400, 'reviewerNote must not exceed 1000 characters')
        Map outcome = null
        sql.withTransaction {
            Map score = sql.firstRow('SELECT id,review_status FROM ai_risk_scores WHERE id=? FOR UPDATE', [id])
            if (score == null) throw new ApiException(404, 'AI risk score not found')
            if (status == 'OPEN') sql.executeUpdate('UPDATE ai_risk_scores SET review_status=?,reviewer_profile_id=NULL,reviewed_at=NULL,reviewer_note=? WHERE id=?', [status,note,id])
            else sql.executeUpdate('UPDATE ai_risk_scores SET review_status=?,reviewer_profile_id=?,reviewed_at=CURRENT_TIMESTAMP,reviewer_note=? WHERE id=?', [status,profile.id,note,id])
            recordConversationAudit(profile.id as Long, 'AI_RISK_REVIEW', 'AI_RISK_SCORE', id, "oldStatus=${score.review_status};newStatus=${status}".toString())
            outcome = [id:id,status:status,reviewer_note:note]
        }
        return outcome
    }

    private Object handleAiOperationalRecommendations(String method) {
        Map profile = requireProfile(currentProfile(false))
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')
        switch (method) {
            case 'GET':
                String status = query('status')?.toUpperCase()
                if (status && !(status in ['OPEN','REVIEWED','DISMISSED','APPROVED'])) throw new ApiException(400, 'Invalid status')
                String where = status ? 'WHERE r.status=?' : ''
                List args = status ? [status] : []
                List rows = sql.rows('''SELECT r.id,r.recommendation_type,r.subject_name,r.model_name,r.model_version,r.score,r.confidence,r.payload,
                          r.status,r.created_at,r.reviewer_profile_id,r.reviewed_at,r.reviewer_note,reviewer.full_name AS reviewer_name
                   FROM ai_operational_recommendations r LEFT JOIN user_profiles reviewer ON reviewer.id=r.reviewer_profile_id ''' + where + ' ORDER BY r.created_at DESC,r.id DESC', args)
                return [items: rows]
            case 'PUT':
                return reviewAiOperationalRecommendation(profile, requestBody())
            default:
                throw new ApiException(405, "Method ${method} is not allowed for AI operational recommendations")
        }
    }

    private Map reviewAiOperationalRecommendation(Map profile, Map body) {
        Long id = asLong(body.id, 'id'); String status = requiredText(body.status, 'status').toUpperCase()
        if (!(status in ['OPEN','REVIEWED','DISMISSED','APPROVED'])) throw new ApiException(400, 'Invalid review status')
        String note = body.reviewerNote == null ? null : body.reviewerNote.toString().trim()
        if (note != null && note.length() > 1000) throw new ApiException(400, 'reviewerNote must not exceed 1000 characters')
        Map outcome = null
        sql.withTransaction {
            Map recommendation = sql.firstRow('SELECT id,status FROM ai_operational_recommendations WHERE id=? FOR UPDATE', [id])
            if (recommendation == null) throw new ApiException(404, 'AI recommendation not found')
            sql.executeUpdate('UPDATE ai_operational_recommendations SET status=?,reviewer_profile_id=?,reviewed_at=CURRENT_TIMESTAMP,reviewer_note=? WHERE id=?', [status,profile.id,note,id])
            recordConversationAudit(profile.id as Long, 'AI_OPERATIONAL_RECOMMENDATION_REVIEW', 'AI_OPERATIONAL_RECOMMENDATION', id, "oldStatus=${recommendation.status};newStatus=${status}")
            outcome = [id:id,status:status,reviewer_note:note]
        }
        return outcome
    }

    private Map listConversationReports(String status, int page, int size) {
        String selectedStatus = normalizeConversationReportStatus(status ?: 'OPEN')
        int safePage = Math.max(page, 0)
        int safeSize = Math.min(Math.max(size, 1), 100)
        Long total = sql.firstRow('SELECT COUNT(*) AS total FROM conversation_reports WHERE status = ?', [selectedStatus]).total as Long
        List content = sql.rows('''
            SELECT r.id AS report_id,r.conversation_id,r.category,r.note,r.status,
                   DATE_FORMAT(r.created_at, '%d/%m/%Y %H:%i') AS created_at,
                   DATE_FORMAT(r.reviewed_at, '%d/%m/%Y %H:%i') AS reviewed_at,
                   r.reviewer_note,c.booking_id,
                   reporter.id AS reporter_profile_id,reporter.full_name AS reporter_name,reporter.role_code AS reporter_role,
                   customer.id AS customer_profile_id,customer.full_name AS customer_name,
                   provider_profile.id AS provider_profile_id,
                   COALESCE(provider.name, provider_profile.full_name) AS provider_name,
                   reviewer.id AS reviewer_profile_id,reviewer.full_name AS reviewer_name
            FROM conversation_reports r
            JOIN conversations c ON c.id = r.conversation_id
            JOIN user_profiles reporter ON reporter.id = r.reporter_profile_id
            JOIN user_profiles customer ON customer.id = c.customer_profile_id
            JOIN user_profiles provider_profile ON provider_profile.id = c.provider_profile_id
            LEFT JOIN providers provider ON provider.owner_profile_id = c.provider_profile_id
            LEFT JOIN user_profiles reviewer ON reviewer.id = r.reviewed_by_profile_id
            WHERE r.status = ? ORDER BY r.created_at ASC,r.id ASC LIMIT ? OFFSET ?
        ''', [selectedStatus, safeSize, safePage * safeSize])
        return [success: true, content: content, page: safePage, size: safeSize,
                totalElements: total ?: 0L, totalPages: total ? Math.ceil((total as double) / safeSize) as long : 0L]
    }

    private Map updateConversationReport(Map profile, Map body) {
        Long reportId = asLong(body.report_id, 'report_id')
        String status = normalizeConversationReportStatus(requiredText(body.status, 'status'))
        String reviewerNote = body.reviewerNote == null ? null : body.reviewerNote.toString().trim()
        if (reviewerNote != null && reviewerNote.length() > 1000) throw new ApiException(400, 'reviewerNote must not exceed 1000 characters')
        Map outcome = null
        sql.withTransaction {
            Map report = sql.firstRow('SELECT id,conversation_id,status,reviewer_note FROM conversation_reports WHERE id = ? FOR UPDATE', [reportId])
            if (report == null) throw new ApiException(404, 'Conversation report not found')
            String oldStatus = report.status as String
            if (status == 'OPEN') {
                sql.executeUpdate('''UPDATE conversation_reports
                    SET status = 'OPEN', reviewed_by_profile_id = NULL, reviewed_at = NULL, reviewer_note = ? WHERE id = ?''', [reviewerNote, reportId])
            } else {
                sql.executeUpdate('''UPDATE conversation_reports
                    SET status = ?, reviewed_by_profile_id = ?, reviewed_at = CURRENT_TIMESTAMP, reviewer_note = ? WHERE id = ?''',
                        [status, profile.id, reviewerNote, reportId])
            }
            recordConversationAudit(profile.id as Long, 'CONVERSATION_REPORT_MODERATED', 'CONVERSATION_REPORT', reportId,
                    "conversationId=${report.conversation_id};oldStatus=${oldStatus};newStatus=${status}")
            outcome = [success: true, report_id: reportId, conversation_id: report.conversation_id, status: status,
                       reviewer_note: reviewerNote]
        }
        return outcome
    }

    private String normalizeConversationReportStatus(String status) {
        String value = status?.trim()?.toUpperCase()
        if (!(value in ['OPEN', 'REVIEWED', 'DISMISSED'])) {
            throw new ApiException(400, 'status must be OPEN, REVIEWED, or DISMISSED')
        }
        return value
    }

    private void recordConversationAudit(Long profileId, String action, String entityType, Long entityId, String metadata) {
        try {
            sql.executeInsert('''INSERT INTO audit_logs (actor_profile_id,action_type,entity_type,entity_id,details_json)
                VALUES (?, ?, ?, ?, CAST(? AS JSON))''', [profileId, action, entityType, entityId,
                JsonOutput.toJson([event: metadata])])
        } catch (Exception ignored) {
            // Deployments predating audit_logs still enforce moderation; never log message bodies as a fallback.
        }
    }

    private Map financeOverview(String type, String withdrawalStatus, String from, String to) {
        List<String> types = ['DEPOSIT', 'ESCROW_HOLD', 'ESCROW_RELEASE', 'COMMISSION_FEE', 'PROVIDER_PAYOUT', 'WITHDRAWAL']
        if (type && !(type.toUpperCase() in types)) throw new ApiException(400, 'Unknown ledger transaction type')
        List<String> allowedWithdrawalStatuses = ['PENDING', 'APPROVED', 'PROCESSING', 'PAID', 'REJECTED', 'FAILED']
        if (withdrawalStatus && !(withdrawalStatus.toUpperCase() in allowedWithdrawalStatuses)) {
            throw new ApiException(400, 'Unknown withdrawal status')
        }

        List bookingArgs = []
        String bookingRange = dateRange('b.created_at', from, to, bookingArgs)
        Map summary = sql.firstRow('''
            SELECT COALESCE(SUM(CASE WHEN b.status IN ('PENDING_APPROVAL','CONFIRMED','CHECKED_IN','IN_SERVICE','SERVICE_DONE','DISPUTED','COMPLETED') THEN b.estimated_price ELSE 0 END),0) AS gmv,
              COALESCE(SUM(b.status = 'DISPUTED'),0) AS disputed_bookings,
              COALESCE(SUM(b.status = 'SERVICE_DONE'),0) AS waiting_customer_confirmation
            FROM bookings b WHERE 1=1 ''' + bookingRange, bookingArgs)
        Map balances = sql.firstRow('''SELECT
              COALESCE((SELECT SUM(pd.amount) FROM payment_deposits pd WHERE pd.status = 'ESCROW_HELD'),0) AS escrow_held,
              COALESCE((SELECT SUM(available_balance + locked_balance) FROM wallets WHERE owner_type = 'USER'),0) AS user_wallets,
              COALESCE((SELECT SUM(available_balance + locked_balance) FROM wallets WHERE owner_type = 'PROVIDER'),0) AS provider_wallets,
              COALESCE((SELECT SUM(available_balance) FROM wallets WHERE owner_type = 'PLATFORM_ADMIN'),0) AS platform_wallets''')
        List transactionArgs = []
        String transactionRange = dateRange('t.created_at', from, to, transactionArgs)
        Map flows = sql.firstRow('''SELECT
              COALESCE(SUM(CASE WHEN t.type = 'COMMISSION_FEE' AND t.amount > 0 THEN t.amount ELSE 0 END),0) AS commission_revenue,
              COALESCE(SUM(CASE WHEN t.type = 'PROVIDER_PAYOUT' AND t.amount > 0 THEN t.amount ELSE 0 END),0) AS provider_payout
            FROM wallet_transactions t WHERE 1=1 ''' + transactionRange, transactionArgs)
        List withdrawalSummaryArgs = []
        String withdrawalRange = dateRange('wr.created_at', from, to, withdrawalSummaryArgs)
        Map withdrawalsSummary = sql.firstRow('''SELECT COALESCE(SUM(status = 'PENDING'),0) AS pending_count,
              COALESCE(SUM(CASE WHEN status = 'PENDING' THEN amount ELSE 0 END),0) AS pending_amount,
              COALESCE(SUM(status IN ('APPROVED', 'PROCESSING')),0) AS awaiting_payout_count,
              COALESCE(SUM(CASE WHEN status IN ('APPROVED', 'PROCESSING') THEN amount ELSE 0 END),0) AS approved_amount,
              COALESCE(SUM(status = 'PAID'),0) AS paid_count,
              COALESCE(SUM(CASE WHEN status = 'PAID' THEN amount ELSE 0 END),0) AS paid_amount
            FROM withdrawal_requests wr WHERE 1=1 ''' + withdrawalRange, withdrawalSummaryArgs)
        String ledgerWhere = 'WHERE 1=1' + (type ? ' AND t.type = ?' : '') + transactionRange
        List ledgerBaseArgs = type ? [type.toUpperCase()] : []
        ledgerBaseArgs.addAll(transactionArgs)

        String ledgerQuery = query('lQuery')?.trim()?.toLowerCase()
        if (ledgerQuery) {
            String lLike = "%${ledgerQuery}%".toString()
            ledgerWhere += ''' AND (CAST(t.id AS CHAR) LIKE ?
                OR CAST(COALESCE(t.booking_id, '') AS CHAR) LIKE ?
                OR LOWER(COALESCE(t.type, '')) LIKE ?
                OR LOWER(COALESCE(t.description, '')) LIKE ?
                OR LOWER(COALESCE(up.full_name, pr.name, CASE WHEN w.owner_type = 'PLATFORM_ADMIN' THEN 'PawCare Platform' ELSE '' END)) LIKE ?)'''
            ledgerBaseArgs.addAll([lLike, lLike, lLike, lLike, lLike])
        }

        String ledgerFrom = '''FROM wallet_transactions t
            JOIN wallets w ON w.id = t.wallet_id
            LEFT JOIN user_profiles up ON w.owner_type = 'USER' AND up.id = w.owner_id
            LEFT JOIN providers pr ON w.owner_type = 'PROVIDER' AND pr.id = w.owner_id '''
        long ledgerTotal = (sql.firstRow("SELECT COUNT(*) AS total ${ledgerFrom}${ledgerWhere}".toString(), ledgerBaseArgs)?.total ?: 0) as long
        int lSize = Math.min(Math.max(integerQuery('lSize', 250), 1), 500)
        int lTotalPages = ledgerTotal > 0 ? (int) Math.ceil((ledgerTotal as double) / lSize) : 1
        int lPage = ledgerTotal > 0 ? Math.min(Math.max(integerQuery('lPage', 0), 0), lTotalPages - 1) : 0
        int lOffset = lPage * lSize
        List ledgerArgs = new ArrayList(ledgerBaseArgs) + [lSize, lOffset]
        List ledger = sql.rows("""
            SELECT DATE_FORMAT(t.created_at, '%d/%m/%Y %H:%i') AS created_at, t.id,t.booking_id,t.type,t.amount,t.balance_before,t.balance_after,t.description, w.owner_type, w.owner_id,
              COALESCE(up.full_name, pr.name, CASE WHEN w.owner_type = 'PLATFORM_ADMIN' THEN 'PawCare Platform' END) AS owner_name
            ${ledgerFrom}${ledgerWhere}
            ORDER BY t.created_at DESC, t.id DESC LIMIT ? OFFSET ?
        """.toString(), ledgerArgs)

        List ledgerDailySeries = sql.rows("""
            SELECT DATE_FORMAT(t.created_at, '%Y-%m-%d') AS day_key,
                   COALESCE(SUM(CASE WHEN t.type = 'PROVIDER_PAYOUT' AND t.amount > 0 THEN t.amount ELSE 0 END), 0) AS payout,
                   COALESCE(SUM(CASE WHEN t.type = 'COMMISSION_FEE' AND t.amount > 0 THEN t.amount ELSE 0 END), 0) AS fee
            FROM wallet_transactions t
            WHERE t.type IN ('PROVIDER_PAYOUT', 'COMMISSION_FEE') AND t.amount > 0 ${transactionRange}
            GROUP BY DATE_FORMAT(t.created_at, '%Y-%m-%d')
            ORDER BY day_key DESC
            LIMIT 12
        """.toString(), transactionArgs).reverse()

        String withdrawalWhere = 'WHERE 1=1' + (withdrawalStatus ? ' AND wr.status = ?' : '') + withdrawalRange
        List withdrawalBaseArgs = withdrawalStatus ? [withdrawalStatus.toUpperCase()] : []
        withdrawalBaseArgs.addAll(withdrawalSummaryArgs)

        String withdrawalQuery = query('wQuery')?.trim()?.toLowerCase()
        if (withdrawalQuery) {
            String wLike = "%${withdrawalQuery}%".toString()
            withdrawalWhere += ''' AND (CAST(wr.id AS CHAR) LIKE ?
                OR CAST(COALESCE(wr.bonita_case_id, '') AS CHAR) LIKE ?
                OR LOWER(COALESCE(wr.payout_reference, '')) LIKE ?
                OR LOWER(COALESCE(up.full_name, pr.name, '')) LIKE ?
                OR LOWER(COALESCE(wr.bank_name, '')) LIKE ?
                OR LOWER(COALESCE(wr.bank_account_no, '')) LIKE ?
                OR LOWER(COALESCE(wr.bank_account_name, '')) LIKE ?)'''
            withdrawalBaseArgs.addAll([wLike, wLike, wLike, wLike, wLike, wLike, wLike])
        }

        String withdrawalFrom = '''FROM withdrawal_requests wr
            JOIN wallets w ON w.id = wr.wallet_id
            LEFT JOIN user_profiles up ON w.owner_type = 'USER' AND up.id = w.owner_id
            LEFT JOIN providers pr ON w.owner_type = 'PROVIDER' AND pr.id = w.owner_id '''
        long withdrawalsTotal = (sql.firstRow("SELECT COUNT(*) AS total ${withdrawalFrom}${withdrawalWhere}".toString(), withdrawalBaseArgs)?.total ?: 0) as long
        int wSize = Math.min(Math.max(integerQuery('wSize', 250), 1), 500)
        int wTotalPages = withdrawalsTotal > 0 ? (int) Math.ceil((withdrawalsTotal as double) / wSize) : 1
        int wPage = withdrawalsTotal > 0 ? Math.min(Math.max(integerQuery('wPage', 0), 0), wTotalPages - 1) : 0
        int wOffset = wPage * wSize
        List withdrawalArgs = new ArrayList(withdrawalBaseArgs) + [wSize, wOffset]
        List withdrawals = sql.rows("""
            SELECT wr.id,wr.wallet_id,wr.amount,wr.bank_name,wr.bank_account_no,wr.bank_account_name,wr.bonita_case_id,wr.payout_reference,wr.status,wr.admin_note,
              DATE_FORMAT(wr.created_at, '%d/%m/%Y %H:%i') AS created_at,
              DATE_FORMAT(wr.reviewed_at, '%d/%m/%Y %H:%i') AS reviewed_at,
              DATE_FORMAT(wr.processing_at, '%d/%m/%Y %H:%i') AS processing_at,
              DATE_FORMAT(wr.paid_at, '%d/%m/%Y %H:%i') AS paid_at,
              DATE_FORMAT(wr.failed_at, '%d/%m/%Y %H:%i') AS failed_at,
              w.owner_type, w.owner_id,
              COALESCE(up.full_name, pr.name) AS owner_name,
              COALESCE(up.email, pr.email) AS owner_email
            ${withdrawalFrom}${withdrawalWhere}
            ORDER BY wr.created_at DESC, wr.id DESC LIMIT ? OFFSET ?
        """.toString(), withdrawalArgs)

        String disputesBaseFrom = '''FROM complaints c
            JOIN user_profiles u ON u.id = c.customer_profile_id
            JOIN providers p ON p.id = c.provider_id
            JOIN bookings b ON b.id = c.booking_id
            LEFT JOIN payment_deposits pd ON pd.booking_id = b.id '''
        String disputesBaseWhere = "WHERE (b.status = 'DISPUTED' OR c.status IN ('OPEN', 'IN_PROGRESS'))"

        Map disputesGlobalRow = sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN b.status = 'DISPUTED' THEN 1 ELSE 0 END), 0) AS disputed_count,
                   COALESCE(SUM(CASE WHEN c.status IN ('OPEN', 'IN_PROGRESS') THEN 1 ELSE 0 END), 0) AS active_complaints,
                   COALESCE(SUM(CASE WHEN b.status = 'DISPUTED' THEN COALESCE(pd.amount, b.estimated_price, 0) ELSE 0 END), 0) AS frozen_escrow
            ${disputesBaseFrom}${disputesBaseWhere}
        """.toString())

        String disputesWhere = disputesBaseWhere
        List disputesArgs = []
        String dScope = query('dScope')?.trim()?.toUpperCase()
        if (dScope == 'DISPUTED') {
            disputesWhere += " AND b.status = 'DISPUTED'"
        } else if (dScope == 'OTHER') {
            disputesWhere += " AND b.status <> 'DISPUTED'"
        }
        String dQuery = query('dQuery')?.trim()?.toLowerCase()
        if (dQuery) {
            String strippedD = dQuery.startsWith('#') ? dQuery.substring(1).trim() : dQuery
            String dLike = "%${strippedD}%".toString()
            disputesWhere += ''' AND (CAST(b.id AS CHAR) LIKE ?
                OR CAST(c.id AS CHAR) LIKE ?
                OR LOWER(COALESCE(u.full_name, '')) LIKE ?
                OR LOWER(COALESCE(p.name, '')) LIKE ?
                OR LOWER(COALESCE(c.content, '')) LIKE ?
                OR LOWER(COALESCE(b.status, '')) LIKE ?
                OR LOWER(COALESCE(c.status, '')) LIKE ?)'''
            disputesArgs.addAll([dLike, dLike, dLike, dLike, dLike, dLike, dLike])
        }

        long disputesTotal = (sql.firstRow("SELECT COUNT(*) AS total ${disputesBaseFrom}${disputesWhere}".toString(), disputesArgs)?.total ?: 0) as long
        int dSize = Math.min(Math.max(integerQuery('dSize', 250), 1), 500)
        int dTotalPages = disputesTotal > 0 ? (int) Math.ceil((disputesTotal as double) / dSize) : 1
        int dPage = disputesTotal > 0 ? Math.min(Math.max(integerQuery('dPage', 0), 0), dTotalPages - 1) : 0
        int dOffset = dPage * dSize
        List disputesPageArgs = new ArrayList(disputesArgs) + [dSize, dOffset]
        List disputes = sql.rows("""
            SELECT c.id AS complaint_id,c.status AS complaint_status,c.content,c.admin_response,DATE_FORMAT(c.created_at, '%d/%m/%Y %H:%i') AS created_at,
                   b.id AS booking_id,b.status AS booking_status,b.estimated_price,u.full_name AS customer_name,p.name AS provider_name,
                   COALESCE(pd.amount, 0) AS escrow_amount,pd.status AS escrow_status
            ${disputesBaseFrom}${disputesWhere}
            ORDER BY c.created_at DESC, c.id DESC LIMIT ? OFFSET ?
        """.toString(), disputesPageArgs)

        List<Long> disputeBookingIds = disputes.collect { it.booking_id as Long }.findAll { it != null }.unique()
        List histories = []
        if (!disputeBookingIds.isEmpty()) {
            String placeholders = disputeBookingIds.collect { '?' }.join(', ')
            histories = sql.rows("""
                SELECT h.booking_id,h.previous_status,h.new_status,h.note,DATE_FORMAT(h.changed_at, '%d/%m/%Y %H:%i') AS changed_at,
                       u.full_name AS actor_name
                FROM booking_status_history h
                LEFT JOIN user_profiles u ON u.id=h.changed_by_profile_id
                WHERE h.booking_id IN (${placeholders})
                ORDER BY h.changed_at DESC
            """.toString(), disputeBookingIds)
        }

        Map result = [
                success        : true,
                from           : from ?: '',
                to             : to ?: '',
                summary        : summary + balances + flows + withdrawalsSummary,
                ledger         : ledger,
                ledgerDailySeries: ledgerDailySeries,
                ledgerMeta     : [
                        page      : lPage,
                        size      : lSize,
                        total     : ledgerTotal,
                        totalPages: lTotalPages,
                        from      : ledgerTotal > 0 ? (lOffset + 1) : 0,
                        to        : ledgerTotal > 0 ? (lOffset + ledger.size()) : 0
                ],
                withdrawals    : withdrawals,
                withdrawalsMeta: [
                        page      : wPage,
                        size      : wSize,
                        total     : withdrawalsTotal,
                        totalPages: wTotalPages,
                        from      : withdrawalsTotal > 0 ? (wOffset + 1) : 0,
                        to        : withdrawalsTotal > 0 ? (wOffset + withdrawals.size()) : 0
                ],
                disputes       : disputes,
                disputesMeta   : [
                        page      : dPage,
                        size      : dSize,
                        total     : disputesTotal,
                        totalPages: dTotalPages,
                        from      : disputesTotal > 0 ? (dOffset + 1) : 0,
                        to        : disputesTotal > 0 ? (dOffset + disputes.size()) : 0
                ],
                disputesStats  : [
                        total           : (disputesGlobalRow?.total ?: 0) as long,
                        filteredTotal   : disputesTotal,
                        disputed        : (disputesGlobalRow?.disputed_count ?: 0) as long,
                        activeComplaints: (disputesGlobalRow?.active_complaints ?: 0) as long,
                        frozenEscrow    : disputesGlobalRow?.frozen_escrow ?: 0G
                ],
                histories      : histories,
                bookingStatuses: sql.rows('SELECT b.status,COUNT(*) AS booking_count,COALESCE(SUM(b.estimated_price),0) AS gross_amount FROM bookings b WHERE 1=1 ' + bookingRange + ' GROUP BY b.status ORDER BY b.status', bookingArgs)
        ]

        if (query('includeDashboard') == 'true') {
            result.dashboard = buildDashboardOverview(from, to)
        }
        return result
    }

    private Map buildDashboardOverview(String from, String to) {
        Map userStats = sql.firstRow('''
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN role_code = 'CUSTOMER' THEN 1 ELSE 0 END), 0) AS customers,
                   COALESCE(SUM(CASE WHEN role_code = 'PROVIDER' THEN 1 ELSE 0 END), 0) AS providers,
                   COALESCE(SUM(CASE WHEN role_code = 'ADMIN' THEN 1 ELSE 0 END), 0) AS admins
            FROM user_profiles
        ''')
        Map providerStats = sql.firstRow('''
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN status IN ('PENDING', 'NEED_MORE_INFO') THEN 1 ELSE 0 END), 0) AS pending_count,
                   COALESCE(SUM(CASE WHEN status = 'APPROVED' THEN 1 ELSE 0 END), 0) AS approved_count,
                   COALESCE(SUM(CASE WHEN status IN ('REJECTED', 'SUSPENDED') THEN 1 ELSE 0 END), 0) AS rejected_count
            FROM providers
        ''')
        List providerBreakdown = sql.rows('''
            SELECT status, COUNT(*) AS count
            FROM providers
            GROUP BY status
            ORDER BY count DESC, status ASC
        ''')
        Map reviewStats = sql.firstRow('''
            SELECT COUNT(*) AS review_count,
                   COALESCE(ROUND(AVG(rating), 1), 0) AS avg_rating
            FROM reviews
            WHERE is_visible = 1
        ''')
        Map complaintStats = sql.firstRow('''
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN status IN ('OPEN', 'IN_PROGRESS') THEN 1 ELSE 0 END), 0) AS open_count
            FROM complaints
        ''')

        List bArgs = []
        String bRange = dateRange('COALESCE(b.created_at, b.booking_start)', from, to, bArgs)
        Map bookingStats = sql.firstRow("""
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN b.status = 'COMPLETED' THEN 1 ELSE 0 END), 0) AS completed_count,
                   COALESCE(SUM(CASE WHEN b.status IN ('CANCELLED', 'REJECTED', 'EXPIRED') THEN 1 ELSE 0 END), 0) AS cancelled_count,
                   COALESCE(SUM(CASE WHEN b.status NOT IN ('COMPLETED', 'CANCELLED', 'REJECTED', 'EXPIRED') THEN 1 ELSE 0 END), 0) AS active_count
            FROM bookings b
            WHERE 1=1 ${bRange}
        """.toString(), bArgs)

        List statusBreakdown = sql.rows("""
            SELECT b.status, COUNT(*) AS count
            FROM bookings b
            WHERE 1=1 ${bRange}
            GROUP BY b.status
            ORDER BY count DESC, b.status ASC
        """.toString(), bArgs)

        List dailySeries = sql.rows("""
            SELECT DATE_FORMAT(COALESCE(b.booking_start, b.created_at), '%Y-%m-%d') AS day_key,
                   COUNT(*) AS count,
                   COALESCE(SUM(b.estimated_price), 0) AS amount
            FROM bookings b
            WHERE COALESCE(b.booking_start, b.created_at) IS NOT NULL ${bRange}
            GROUP BY DATE_FORMAT(COALESCE(b.booking_start, b.created_at), '%Y-%m-%d')
            ORDER BY day_key DESC
            LIMIT 12
        """.toString(), bArgs).reverse()

        List recentBookings = sql.rows("""
            SELECT b.*, p.name AS provider_name
            FROM bookings b
            JOIN providers p ON p.id = b.provider_id
            WHERE 1=1 ${bRange}
            ORDER BY b.id DESC
            LIMIT 6
        """.toString(), bArgs)

        return [
                users            : [
                        total    : (userStats?.total ?: 0) as long,
                        customers: (userStats?.customers ?: 0) as long,
                        providers: (userStats?.providers ?: 0) as long,
                        admins   : (userStats?.admins ?: 0) as long
                ],
                providers        : [
                        total    : (providerStats?.total ?: 0) as long,
                        pending  : (providerStats?.pending_count ?: 0) as long,
                        approved : (providerStats?.approved_count ?: 0) as long,
                        rejected : (providerStats?.rejected_count ?: 0) as long,
                        breakdown: providerBreakdown
                ],
                bookings         : [
                        total          : (bookingStats?.total ?: 0) as long,
                        completed      : (bookingStats?.completed_count ?: 0) as long,
                        active         : (bookingStats?.active_count ?: 0) as long,
                        cancelled      : (bookingStats?.cancelled_count ?: 0) as long,
                        statusBreakdown: statusBreakdown,
                        dailySeries    : dailySeries,
                        recent         : recentBookings
                ],
                reviews          : [
                        count    : (reviewStats?.review_count ?: 0) as long,
                        avgRating: reviewStats?.avg_rating ?: 0G
                ],
                complaints       : [
                        total    : (complaintStats?.total ?: 0) as long,
                        openCount: (complaintStats?.open_count ?: 0) as long
                ]
        ]
    }

    private Map decideWithdrawal(Map profile, Map body) {
        Long id = asLong(body.id, 'id')
        Object rawDecision = body.decision != null ? body.decision : body.status
        String decision = requiredText(rawDecision, 'decision').toUpperCase()
        if (!(decision in ['APPROVED', 'REJECTED', 'PROCESSING', 'PAID', 'FAILED'])) {
            throw new ApiException(400, 'decision must be APPROVED, REJECTED, PROCESSING, PAID, or FAILED')
        }
        String rawNote = (body.admin_note != null ? body.admin_note : body.adminNote)?.toString()?.trim()
        String note = rawNote ? rawNote : null
        String rawRef = (body.payout_reference != null ? body.payout_reference : body.payoutReference)?.toString()?.trim()
        String payoutReference = rawRef ? rawRef : null

        Map outcome = null
        sql.withTransaction {
            Map wr = sql.firstRow('SELECT * FROM withdrawal_requests WHERE id = ? FOR UPDATE', [id])
            if (wr == null) throw new ApiException(404, 'Withdrawal request not found')
            String current = (wr.status ?: '').toString().toUpperCase()

            // Idempotent retry: re-submitting the exact same decision never double-deducts or double-refunds.
            if (current == decision) {
                outcome = [success: true, id: id, status: current, idempotent: true]
                return
            }

            Map<String, List<String>> allowedTransitions = [
                    PENDING   : ['APPROVED', 'REJECTED'],
                    APPROVED  : ['PROCESSING', 'FAILED'],
                    PROCESSING: ['PAID', 'FAILED']
            ]
            if (!(decision in (allowedTransitions[current] ?: []))) {
                throw new ApiException(409, "Invalid withdrawal transition from ${current} to ${decision}".toString())
            }

            Map wallet = sql.firstRow('SELECT * FROM wallets WHERE id = ? FOR UPDATE', [wr.wallet_id])
            if (wallet == null) throw new ApiException(404, 'Wallet not found')
            if (hasTerminalWithdrawalLedgerEntry(wallet.id as Long, id)) {
                throw new ApiException(409, "Withdrawal request #${id} already has a settlement/refund ledger entry and requires manual reconciliation".toString())
            }

            BigDecimal amount = (wr.amount as BigDecimal).setScale(2, java.math.RoundingMode.HALF_UP)
            BigDecimal available = (wallet.available_balance as BigDecimal).setScale(2, java.math.RoundingMode.HALF_UP)
            BigDecimal locked = (wallet.locked_balance as BigDecimal).setScale(2, java.math.RoundingMode.HALF_UP)
            if (locked < amount) {
                throw new ApiException(409, "Reserved locked balance is insufficient for withdrawal request #${id}".toString())
            }

            if (decision == 'APPROVED') {
                // Keep funds locked in locked_balance until manual bank payout is reconciled as PAID.
                sql.executeUpdate('''UPDATE withdrawal_requests
                    SET status = 'APPROVED',
                        admin_note = COALESCE(?, admin_note),
                        reviewed_by_profile_id = ?,
                        reviewed_at = CURRENT_TIMESTAMP
                    WHERE id = ?''', [note, profile.id, id])
                recordWithdrawalAuditAndNotification(profile.id as Long, wallet, id, amount, decision,
                        "Yêu cầu rút tiền #${id} đã được duyệt và đang chờ chuyển khoản thủ công.".toString())
            } else if (decision == 'REJECTED') {
                sql.executeUpdate('UPDATE wallets SET available_balance = ?, locked_balance = ? WHERE id = ?',
                        [available + amount, locked - amount, wallet.id])
                sql.executeInsert('''INSERT INTO wallet_transactions
                    (wallet_id, booking_id, type, amount, balance_before, balance_after, description)
                    VALUES (?, NULL, 'WITHDRAWAL', ?, ?, ?, ?)''',
                    [wallet.id, amount, available, available + amount, "Withdrawal rejected; amount returned, request #${id}".toString()])
                sql.executeUpdate('''UPDATE withdrawal_requests
                    SET status = 'REJECTED',
                        admin_note = COALESCE(?, admin_note),
                        reviewed_by_profile_id = ?,
                        reviewed_at = CURRENT_TIMESTAMP
                    WHERE id = ?''', [note, profile.id, id])
                recordWithdrawalAuditAndNotification(profile.id as Long, wallet, id, amount, decision,
                        "Yêu cầu rút tiền #${id} bị từ chối; số dư đã được hoàn lại vào ví.".toString())
            } else if (decision == 'PROCESSING') {
                String resolvedRef = payoutReference ?: (wr.payout_reference?.toString()?.trim() ?: "MANUAL-${id}".toString())
                sql.executeUpdate('''UPDATE withdrawal_requests
                    SET status = 'PROCESSING',
                        payout_reference = ?,
                        processing_at = CURRENT_TIMESTAMP,
                        admin_note = COALESCE(?, admin_note)
                    WHERE id = ?''', [resolvedRef, note, id])
                recordWithdrawalAuditAndNotification(profile.id as Long, wallet, id, amount, decision,
                        "Yêu cầu rút tiền #${id} đang chờ chuyển khoản và đối soát thủ công.".toString())
            } else if (decision == 'PAID') {
                sql.executeUpdate('UPDATE wallets SET locked_balance = ? WHERE id = ?',
                        [locked - amount, wallet.id])
                sql.executeInsert('''INSERT INTO wallet_transactions
                    (wallet_id, booking_id, type, amount, balance_before, balance_after, description)
                    VALUES (?, NULL, 'WITHDRAWAL', ?, ?, ?, ?)''',
                    [wallet.id, amount.negate(), locked, locked - amount, "Withdrawal marked paid after manual reconciliation, request #${id}".toString()])
                sql.executeUpdate('''UPDATE withdrawal_requests
                    SET status = 'PAID',
                        payout_reference = COALESCE(?, payout_reference),
                        paid_at = CURRENT_TIMESTAMP,
                        admin_note = COALESCE(?, admin_note)
                    WHERE id = ?''', [payoutReference, note, id])
                recordWithdrawalAuditAndNotification(profile.id as Long, wallet, id, amount, decision,
                        "Yêu cầu rút tiền #${id} đã được chi trả và đối soát hoàn tất.".toString())
            } else if (decision == 'FAILED') {
                sql.executeUpdate('UPDATE wallets SET available_balance = ?, locked_balance = ? WHERE id = ?',
                        [available + amount, locked - amount, wallet.id])
                sql.executeInsert('''INSERT INTO wallet_transactions
                    (wallet_id, booking_id, type, amount, balance_before, balance_after, description)
                    VALUES (?, NULL, 'WITHDRAWAL', ?, ?, ?, ?)''',
                    [wallet.id, amount, available, available + amount, "Withdrawal failed; amount returned, request #${id}".toString()])
                sql.executeUpdate('''UPDATE withdrawal_requests
                    SET status = 'FAILED',
                        payout_reference = COALESCE(?, payout_reference),
                        failed_at = CURRENT_TIMESTAMP,
                        admin_note = COALESCE(?, admin_note)
                    WHERE id = ?''', [payoutReference, note, id])
                recordWithdrawalAuditAndNotification(profile.id as Long, wallet, id, amount, decision,
                        "Yêu cầu rút tiền #${id} chi trả không thành công; số dư đã được hoàn lại vào ví.".toString())
            }
            outcome = [success: true, id: id, status: decision]
        }
        return outcome
    }

    private boolean hasTerminalWithdrawalLedgerEntry(Long walletId, Long requestId) {
        java.util.regex.Pattern pattern = java.util.regex.Pattern.compile("(?i).*\\b(?:request\\s*#|yeu\\s*cau\\s*)${requestId}(?!\\d).*")
        List<Map> existing = sql.rows(
                "SELECT description FROM wallet_transactions WHERE wallet_id = ? AND type = 'WITHDRAWAL'",
                [walletId])
        return existing.any { Map row ->
            String desc = (row.description ?: '').toString()
            if (desc.toLowerCase().contains('reserved in locked balance')) return false
            return pattern.matcher(desc).matches()
        }
    }

    private void recordWithdrawalAuditAndNotification(Long actorProfileId, Map wallet, Long withdrawalId,
                                                      BigDecimal amount, String decision, String message) {
        try {
            sql.executeInsert('''INSERT INTO audit_logs(actor_profile_id, action_type, entity_type, entity_id, details_json)
                VALUES (?, ?, 'WITHDRAWAL', ?, CAST(? AS JSON))''',
                    [actorProfileId, "WITHDRAWAL_${decision}".toString(), withdrawalId,
                     JsonOutput.toJson([amount: amount.toPlainString(), decision: decision])])
        } catch (Exception ignored) {}

        Long ownerProfileId = null
        String ownerType = (wallet.owner_type ?: '').toString()
        if (ownerType == 'USER') {
            ownerProfileId = wallet.owner_id as Long
        } else if (ownerType == 'PROVIDER') {
            Map provider = sql.firstRow('SELECT owner_profile_id FROM providers WHERE id = ?', [wallet.owner_id])
            ownerProfileId = provider?.owner_profile_id as Long
        }
        if (ownerProfileId != null) {
            notifyProfile(ownerProfileId, 'Cập nhật yêu cầu rút tiền', message, 'WITHDRAWAL', 'WITHDRAWAL', withdrawalId)
        }
    }

    private Map resolveDispute(Map profile, Map body) {
        Long complaintId = asLong(body.complaint_id, 'complaint_id')
        String action = requiredText(body.action ?: 'REFUND_TO_CUSTOMER', 'action').toUpperCase()
        if (!(action in ['REFUND_TO_CUSTOMER', 'RELEASE_TO_PROVIDER'])) {
            throw new ApiException(400, 'action must be REFUND_TO_CUSTOMER or RELEASE_TO_PROVIDER')
        }
        String note = body.admin_note?.toString()?.trim() ?: 'Force refund approved by admin'
        Map outcome = null
        sql.withTransaction {
            Map complaint = sql.firstRow('SELECT * FROM complaints WHERE id = ? FOR UPDATE', [complaintId])
            if (complaint == null) throw new ApiException(404, 'Complaint not found')
            Map booking = sql.firstRow("SELECT * FROM bookings WHERE id = ? FOR UPDATE", [complaint.booking_id])
            if (booking == null) throw new ApiException(404, 'Booking not found')
            if (booking.status != 'DISPUTED') throw new ApiException(409, 'Only a DISPUTED booking can be resolved')
            Map deposit = sql.firstRow("SELECT * FROM payment_deposits WHERE booking_id = ? AND status = 'ESCROW_HELD' FOR UPDATE", [complaint.booking_id])
            if (deposit == null) throw new ApiException(409, 'This dispute has no escrow currently held')
            Map wallet = sql.firstRow("SELECT * FROM wallets WHERE owner_type = 'USER' AND owner_id = ? FOR UPDATE", [complaint.customer_profile_id])
            if (wallet == null) throw new ApiException(409, 'Customer wallet not found')
            BigDecimal amount = deposit.amount as BigDecimal
            BigDecimal locked = wallet.locked_balance as BigDecimal
            BigDecimal available = wallet.available_balance as BigDecimal
            if (locked < amount) throw new ApiException(409, 'Escrow balance is inconsistent')
            if (action == 'REFUND_TO_CUSTOMER') {
                sql.executeUpdate('UPDATE wallets SET available_balance = available_balance + ?, locked_balance = locked_balance - ? WHERE id = ?', [amount, amount, wallet.id])
                sql.executeInsert('''INSERT INTO wallet_transactions
                    (wallet_id, booking_id, type, amount, balance_before, balance_after, description)
                    VALUES (?, ?, 'ESCROW_RELEASE', ?, ?, ?, ?)''',
                    [wallet.id, complaint.booking_id, amount, available, available + amount, "Admin dispute refund #${complaintId}: ${note}".toString()])
                sql.executeUpdate("UPDATE bookings SET status = 'CANCELLED', cancel_reason = ? WHERE id = ?", ['Admin dispute refund', booking.id])
            } else {
                Map provider = sql.firstRow("SELECT * FROM wallets WHERE owner_type = 'PROVIDER' AND owner_id = ? FOR UPDATE", [booking.provider_id])
                if (provider == null) throw new ApiException(409, 'Provider wallet not found')
                Map platform = sql.firstRow("SELECT * FROM wallets WHERE owner_type = 'PLATFORM_ADMIN' AND owner_id = 0 FOR UPDATE")
                if (platform == null) throw new ApiException(409, 'Platform wallet not found')
                BigDecimal fee = amount.multiply(new BigDecimal('0.10')).setScale(2, java.math.RoundingMode.HALF_UP)
                BigDecimal payout = amount.subtract(fee)
                BigDecimal providerAvailable = provider.available_balance as BigDecimal
                BigDecimal platformAvailable = platform.available_balance as BigDecimal
                sql.executeUpdate('UPDATE wallets SET locked_balance = locked_balance - ? WHERE id = ?', [amount, wallet.id])
                sql.executeInsert("INSERT INTO wallet_transactions (wallet_id,booking_id,type,amount,balance_before,balance_after,description) VALUES (?,?, 'ESCROW_RELEASE', ?,?,?,?)", [wallet.id, booking.id, amount.negate(), locked, locked - amount, "Escrow settled after dispute #${complaintId}".toString()])
                sql.executeUpdate('UPDATE wallets SET available_balance = available_balance + ? WHERE id = ?', [payout, provider.id])
                sql.executeInsert("INSERT INTO wallet_transactions (wallet_id,booking_id,type,amount,balance_before,balance_after,description) VALUES (?,?, 'PROVIDER_PAYOUT', ?,?,?,?)", [provider.id, booking.id, payout, providerAvailable, providerAvailable + payout, "Provider payout after dispute #${complaintId}".toString()])
                sql.executeUpdate('UPDATE wallets SET available_balance = available_balance + ? WHERE id = ?', [fee, platform.id])
                sql.executeInsert("INSERT INTO wallet_transactions (wallet_id,booking_id,type,amount,balance_before,balance_after,description) VALUES (?,?, 'COMMISSION_FEE', ?,?,?,?)", [platform.id, booking.id, fee, platformAvailable, platformAvailable + fee, "Platform commission after dispute #${complaintId}".toString()])
                sql.executeUpdate("UPDATE bookings SET status = 'COMPLETED' WHERE id = ?", [booking.id])
            }
            sql.executeUpdate("UPDATE payment_deposits SET status = 'EXPIRED' WHERE id = ?", [deposit.id])
            sql.executeUpdate("UPDATE complaints SET status = 'RESOLVED', admin_response = ?, resolved_at = CURRENT_TIMESTAMP WHERE id = ?", [note, complaintId])
            String finalStatus = action == 'REFUND_TO_CUSTOMER' ? 'CANCELLED' : 'COMPLETED'
            addBookingHistory(booking.id as Long, 'DISPUTED', finalStatus, profile.id as Long, note)
            notifyProfile(complaint.customer_profile_id as Long, 'Tranh chấp đã xử lý', action == 'REFUND_TO_CUSTOMER' ? "Escrow Booking #${booking.id} đã hoàn về ví." : "Escrow Booking #${booking.id} đã giải ngân cho Provider.", 'COMPLAINT', 'COMPLAINT', complaintId)
            outcome = [success: true, complaint_id: complaintId, booking_id: booking.id, status: finalStatus, action: action, amount: amount]
        }
        return outcome
    }

    private String dateRange(String column, String from, String to, List args) {
        if (from && !(from ==~ /\\d{4}-\\d{2}-\\d{2}/)) throw new ApiException(400, 'from must use yyyy-MM-dd')
        if (to && !(to ==~ /\\d{4}-\\d{2}-\\d{2}/)) throw new ApiException(400, 'to must use yyyy-MM-dd')
        if (from && to && from > to) throw new ApiException(400, 'from cannot be after to')
        String result = ''
        if (from) { result += " AND ${column} >= ?"; args << from + ' 00:00:00' }
        if (to) { result += " AND ${column} < DATE_ADD(?, INTERVAL 1 DAY)"; args << to + ' 00:00:00' }
        return result
    }

    private Map createComplaint(Map profile, Map body) {
        requireRole(profile, ['CUSTOMER'])
        Long bookingId = asLong(body.booking_id, 'booking_id')
        Map booking = bookingById(bookingId)
        if ((booking.customer_profile_id as Long) != (profile.id as Long)) {
            throw new ApiException(403, 'You can only create a complaint for your own booking')
        }
        String content = requiredText(body.content, 'content')
        List keys = sql.executeInsert('''
            INSERT INTO complaints (booking_id, customer_profile_id, provider_id, content)
            VALUES (?, ?, ?, ?)
        ''', [bookingId, profile.id, booking.provider_id, content])
        Long id = keys[0][0] as Long
        Map provider = sql.firstRow('SELECT owner_profile_id FROM providers WHERE id = ?', [booking.provider_id])
        notifyProfile(provider.owner_profile_id as Long, 'New complaint',
                "Booking #${bookingId} has a new complaint", 'COMPLAINT', 'COMPLAINT', id)
        return [success: true, id: id, data: sql.firstRow('SELECT * FROM complaints WHERE id = ?', [id])]
    }

    private Map updateComplaint(Map profile, Map body) {
        if (!isAdmin(profile)) throw new ApiException(403, 'Admin permission is required')
        Long id = asLong(body.id, 'id')
        String status = requiredText(body.status, 'status').toUpperCase()
        if (!(status in ['OPEN', 'IN_PROGRESS', 'RESOLVED', 'REJECTED'])) {
            throw new ApiException(400, 'status must be OPEN, IN_PROGRESS, RESOLVED, or REJECTED')
        }
        int affected = sql.executeUpdate('''
            UPDATE complaints
            SET status = ?, admin_response = COALESCE(?, admin_response),
                resolved_at = CASE WHEN ? IN ('RESOLVED', 'REJECTED') THEN CURRENT_TIMESTAMP ELSE resolved_at END
            WHERE id = ?
        ''', [status, body.admin_response, status, id])
        if (affected == 0) throw new ApiException(404, 'Complaint not found')
        Map complaint = sql.firstRow('SELECT * FROM complaints WHERE id = ?', [id])
        notifyProfile(complaint.customer_profile_id as Long, 'Complaint updated',
                "Complaint #${id} is now ${status}", 'COMPLAINT', 'COMPLAINT', id)
        return [success: true, id: id, data: complaint]
    }

    private Object handleNotifications(String method) {
        Map profile = requireProfile(currentProfile(false))
        switch (method) {
            case 'GET':
                boolean allScope = isAdmin(profile) && query('all') == 'true'
                Map result = allScope
                        ? listRows('notifications', null, [])
                        : listRows('notifications', 'recipient_profile_id = ?', [profile.id])
                long unreadCount = allScope
                        ? ((sql.firstRow('SELECT COUNT(*) AS cnt FROM notifications WHERE is_read = 0 OR is_read IS NULL')?.cnt ?: 0) as long)
                        : ((sql.firstRow('SELECT COUNT(*) AS cnt FROM notifications WHERE recipient_profile_id = ? AND (is_read = 0 OR is_read IS NULL)', [profile.id])?.cnt ?: 0) as long)
                result.unreadCount = unreadCount
                return result
            case 'PUT':
                Long id = asLong(requestBody().id, 'id')
                int affected = sql.executeUpdate('''
                    UPDATE notifications SET is_read = 1, read_at = CURRENT_TIMESTAMP
                    WHERE id = ? AND recipient_profile_id = ?
                ''', [id, profile.id])
                if (affected == 0) throw new ApiException(404, 'Notification not found')
                return [success: true, id: id]
            default:
                throw new ApiException(405, "Method ${method} is not allowed for notifications")
        }
    }

    private Map bookingById(Long id) {
        Map booking = sql.firstRow('SELECT * FROM bookings WHERE id = ?', [id])
        if (booking == null) throw new ApiException(404, 'Booking not found')
        return booking
    }

    private boolean providerOwnedByProfile(Long providerId, Long profileId) {
        return sql.firstRow('SELECT id FROM providers WHERE id = ? AND owner_profile_id = ?', [providerId, profileId]) != null
    }

    private void assertStaffIsAvailable(Long staffId, String startAt, Integer durationMinutes) {
        Map conflict = sql.firstRow('''
            SELECT id FROM bookings
            WHERE staff_id = ? AND status IN ('PENDING', 'CONFIRMED', 'CHECKED_IN', 'IN_SERVICE')
              AND booking_start < DATE_ADD(?, INTERVAL ? MINUTE)
              AND booking_end > ?
            LIMIT 1
        ''', [staffId, startAt, durationMinutes, startAt])
        if (conflict != null) throw new ApiException(409, 'Selected staff already has an overlapping booking')
    }

    private void assertBookingTransition(String previous, String next) {
        Map<String, List<String>> allowed = [
                PENDING    : ['CONFIRMED', 'REJECTED', 'CANCELLED'],
                CONFIRMED  : ['CHECKED_IN', 'CANCELLED'],
                CHECKED_IN : ['IN_SERVICE', 'CANCELLED'],
                IN_SERVICE : ['COMPLETED'],
                COMPLETED  : [], REJECTED: [], CANCELLED: []
        ]
        if (!(next in (allowed[previous] ?: []))) {
            throw new ApiException(400, "Cannot change booking from ${previous} to ${next}")
        }
    }

    private void addBookingHistory(Long bookingId, String previous, String next, Long actorId, String note) {
        sql.executeInsert('''
            INSERT INTO booking_status_history (booking_id, previous_status, new_status, changed_by_profile_id, note)
            VALUES (?, ?, ?, ?, ?)
        ''', [bookingId, previous, next, actorId, note])
    }

    private void notifyProfile(Long recipientProfileId, String title, String content,
                               String type, String referenceType, Long referenceId) {
        if (recipientProfileId == null) return
        sql.executeInsert('''
            INSERT INTO notifications (recipient_profile_id, title, content, notification_type, reference_type, reference_id)
            VALUES (?, ?, ?, ?, ?, ?)
        ''', [recipientProfileId, title, content, type, referenceType, referenceId])
    }

    private String requiredText(Object value, String fieldName) {
        if (value == null || value.toString().trim().isEmpty()) throw new ApiException(400, "${fieldName} is required")
        return value.toString().trim()
    }

    private int integerBody(Object value, String fieldName) {
        try { return Integer.parseInt(value.toString()) }
        catch (Exception ignored) { throw new ApiException(400, "${fieldName} must be an integer") }
    }

    private Map insert(String table, List<String> allowedFields, Map body) {
        List<String> fields = allowedFields.findAll { body.containsKey(it) }

        if (fields.isEmpty()) {
            throw new ApiException(400, 'Request body has no valid fields')
        }

        String columns = fields.join(', ')
        String placeholders = fields.collect { '?' }.join(', ')
        List values = new ArrayList(fields.collect { body[it] })
        String insertSql = "INSERT INTO ${table} (${columns}) VALUES (${placeholders})".toString()

        List keys
        try {
            keys = sql.executeInsert(insertSql, values)
        } catch (java.sql.SQLIntegrityConstraintViolationException dupEx) {
            throw new ApiException(409, table == 'service_categories'
                    ? 'Tên danh mục đã tồn tại trong hệ thống.'
                    : (dupEx.message ?: 'Dữ liệu bị trùng lặp hoặc vi phạm ràng buộc'))
        }

        Long id = keys[0][0] as Long
        Map created = sql.firstRow("SELECT * FROM ${table} WHERE id = ?".toString(), [id])

        return [
                success: true,
                id     : id,
                data   : created != null ? new LinkedHashMap(created) : [id: id]
        ]
    }

    private Map update(String table, List<String> allowedFields, Map body) {
        Long id = asLong(body.id, 'id')
        List<String> fields = allowedFields.findAll { body.containsKey(it) }

        if (fields.isEmpty()) {
            throw new ApiException(400, 'Request body has no valid fields to update')
        }

        String assignments = fields.collect { "${it} = ?" }.join(', ')
        List values = new ArrayList(fields.collect { body[it] })
        values << id
        String updateSql = "UPDATE ${table} SET ${assignments}, updated_at = CURRENT_TIMESTAMP WHERE id = ?".toString()

        int affected
        try {
            affected = sql.executeUpdate(updateSql, values)
        } catch (java.sql.SQLIntegrityConstraintViolationException dupEx) {
            throw new ApiException(409, dupEx.message ?: 'Dữ liệu bị trùng lặp hoặc vi phạm ràng buộc')
        }

        if (affected == 0) {
            throw new ApiException(404, 'Record not found')
        }

        Map updated = sql.firstRow("SELECT * FROM ${table} WHERE id = ?".toString(), [id])
        return [
                success: true,
                id     : id,
                data   : updated != null ? new LinkedHashMap(updated) : [id: id]
        ]
    }

    private Map listRows(String table,
                         String whereClause,
                         List values = [],
                         String selectedColumns = '*',
                         String orderColumn = 'id') {
        int requestedPage = Math.max(integerQuery('p', integerQuery('page', 0)), 0)
        int count = Math.min(Math.max(integerQuery('c', integerQuery('size', 20)), 1), 500)

        String where = whereClause ? " WHERE ${whereClause}" : ''
        List baseArgs = new ArrayList(values ?: [])
        long total = (sql.firstRow("SELECT COUNT(*) AS total FROM ${table}${where}".toString(), baseArgs)?.total ?: 0) as long
        int totalPages = total > 0 ? (int) Math.ceil((total as double) / count) : 1
        int page = total > 0 ? Math.min(requestedPage, totalPages - 1) : 0
        int offset = page * count

        String query = "SELECT ${selectedColumns} FROM ${table}${where} ORDER BY ${orderColumn} DESC LIMIT ? OFFSET ?"
        List parameters = new ArrayList(baseArgs)
        parameters << count
        parameters << offset

        List rows = sql.rows(query.toString(), parameters)

        return [
                page      : page,
                count     : count,
                total     : total,
                totalPages: totalPages,
                from      : total > 0 ? (offset + 1) : 0,
                to        : total > 0 ? (offset + rows.size()) : 0,
                data      : rows
        ]
    }

    private Map currentProfile(boolean failWhenMissing = true) {
        Map profile = sql.firstRow(
                'SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1',
                [currentBonitaUserId()]
        )

        /*
         * Development organizations are imported by Bonita with runtime-generated
         * user IDs.  The original PawCare seed used fixed IDs (10001..10003), so
         * a real Bonita Administrator could otherwise be rejected before the API
         * reached its role check.  The Bonita session profile is authoritative for
         * this compatibility path; a regular customer can never reach it.
         *
         * Keep the returned PawCare profile for audit/reviewer foreign keys.  The
         * legacy row is deliberately limited to the seeded ADMIN identity rather
         * than selecting an arbitrary administrator profile.
         */
        if (profile == null && hasBonitaAdministratorProfile()) {
            profile = sql.firstRow('''
                SELECT * FROM user_profiles
                WHERE role_code = 'ADMIN' AND is_active = 1
                ORDER BY (bonita_user_id = 10003) DESC, (email = 'admin.demo@pawcare.local') DESC, id ASC
                LIMIT 1
            ''')
        }

        if (profile == null && failWhenMissing) {
            throw new ApiException(
                    403,
                    'Your Bonita account has not been linked to a PawCare profile yet'
            )
        }

        return profile
    }

    private Long currentBonitaUserId() {
        return context.apiSession.userId as Long
    }

    private boolean hasBonitaAdministratorProfile() {
        try {
            Long uid = currentBonitaUserId()
            if (uid != null && uid > 0 && context?.apiClient?.identityAPI != null) {
                def memberships = context.apiClient.identityAPI.getUserMemberships(
                        uid, 0, 100, org.bonitasoft.engine.identity.UserMembershipCriterion.ROLE_NAME_ASC
                ) ?: []
                boolean hasNonAdminPawCareRole = memberships.any { m ->
                    (m?.roleName ?: '') in ['Customer', 'Provider']
                }
                if (hasNonAdminPawCareRole) return false
                return memberships.any { m -> m?.roleName == 'Administrator' }
            }
        } catch (Exception ignored) {}
        try {
            if (context?.apiClient == null && context?.apiSession?.hasProperty('profiles')) {
                return (context.apiSession.profiles ?: []).contains('Administrator')
            }
        } catch (Exception ignored) {}
        return false
    }

    private Map requireProfile(Map profile) {
        if (profile == null) {
            throw new ApiException(
                    403,
                    'Your Bonita account has not been linked to a PawCare profile yet'
            )
        }

        return profile
    }

    private void requireAdmin() {
        Map profile = requireProfile(currentProfile(false))
        requireRole(profile, ['ADMIN'])
    }

    private void requireRole(Map profile, List<String> roles) {
        if (!(profile.role_code in roles)) {
            throw new ApiException(403, 'You do not have permission for this action')
        }
    }

    private boolean isAdmin(Map profile) {
        return profile?.role_code == 'ADMIN'
    }

    private Long ownedProviderId(Map profile) {
        Map provider = sql.firstRow(
                "SELECT id FROM providers WHERE owner_profile_id = ? AND status = 'APPROVED' AND is_active = 1",
                [profile.id]
        )

        if (provider == null) {
            throw new ApiException(403, 'Provider approval is required before this business action')
        }

        return provider.id as Long
    }

    private void assertPetOwner(Long petId, Long profileId) {
        assertOwned(
                'SELECT id FROM pets WHERE id = ? AND owner_profile_id = ?',
                [petId, profileId]
        )
    }

    private void assertProviderOwner(Long providerId, Long profileId) {
        assertOwned(
                'SELECT id FROM providers WHERE id = ? AND owner_profile_id = ?',
                [providerId, profileId]
        )
    }

    private void assertServiceOwner(Long serviceId, Long providerId) {
        assertOwned(
                'SELECT id FROM services WHERE id = ? AND provider_id = ?',
                [serviceId, providerId]
        )
    }

    private void assertStaffOwner(Long staffId, Long providerId) {
        assertOwned(
                'SELECT id FROM staff WHERE id = ? AND provider_id = ?',
                [staffId, providerId]
        )
    }

    private void assertStaffBelongsToProvider(Long staffId, Long providerId) {
        assertStaffOwner(staffId, providerId)
    }

    private void assertScheduleOwner(Long scheduleId, Long providerId) {
        assertOwned(
                'SELECT ss.id FROM staff_schedules ss ' +
                        'JOIN staff s ON s.id = ss.staff_id ' +
                        'WHERE ss.id = ? AND s.provider_id = ?',
                [scheduleId, providerId]
        )
    }

    private void assertOwned(String query, List parameters) {
        if (sql.firstRow(query, parameters) == null) {
            throw new ApiException(403, 'You do not own this record or it does not exist')
        }
    }

    private Map requestBody() {
        try {
            String raw = request.reader.text?.trim()

            if (!raw) {
                return [:]
            }

            Object parsed = new JsonSlurper().parseText(raw)

            if (!(parsed instanceof Map)) {
                throw new ApiException(400, 'Request body must be a JSON object')
            }

            return parsed as Map
        } catch (ApiException exception) {
            throw exception
        } catch (Exception ignored) {
            throw new ApiException(400, 'Request body is not valid JSON')
        }
    }

    private String query(String name) {
        return request.getParameter(name)
    }

    private int integerQuery(String name, int defaultValue) {
        String value = query(name)

        if (!value) {
            return defaultValue
        }

        try {
            return Integer.parseInt(value)
        } catch (NumberFormatException ignored) {
            throw new ApiException(400, "${name} must be an integer")
        }
    }

    private Long asLong(Object value, String fieldName) {
        if (value == null || value.toString().trim().isEmpty()) {
            throw new ApiException(400, "${fieldName} is required")
        }

        try {
            return Long.parseLong(value.toString())
        } catch (NumberFormatException ignored) {
            throw new ApiException(400, "${fieldName} must be a number")
        }
    }
}
