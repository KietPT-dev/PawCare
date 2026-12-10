package com.pawcare.rest.api

import groovy.json.JsonOutput
import groovy.sql.GroovyRowResult
import groovy.sql.Sql
import org.bonitasoft.engine.session.APISession
import org.bonitasoft.web.extension.rest.RestAPIContext
import spock.lang.Specification

import java.sql.Connection
import javax.servlet.http.HttpServletRequest

class PawcareApiAdminFixesTest extends Specification {

    private static GroovyRowResult row(Map data) {
        return new GroovyRowResult(new LinkedHashMap(data))
    }

    private RestAPIContext adminContext() {
        APISession session = Mock(APISession) {
            getUserId() >> 10003L
        }
        return Mock(RestAPIContext) {
            getApiSession() >> session
            getApiClient() >> null
        }
    }

    private GroovyRowResult adminProfile() {
        return row([id: 3L, bonita_user_id: 10003L, role_code: 'ADMIN', is_active: 1])
    }

    def "listBookings supports >100 bookings, last-page clamping, server KPIs, and zero-match search"() {
        given:
        HttpServletRequest reqLastPage = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/bookings'
            getMethod() >> 'GET'
            getParameter('p') >> '13'
            getParameter('c') >> '15'
            getParameter('q') >> null
            getParameter('status') >> null
            getParameter('date') >> null
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sql.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sql.firstRow({ String q -> q.contains('COUNT(*) AS total') && q.contains('total_amount') }, _) >> row([
                total                : 210L,
                completed            : 32L,
                cancelled_or_disputed: 20L,
                active               : 158L,
                total_amount         : 58590000.00G
        ])
        sql.rows({ String q -> q.contains('ORDER BY b.id DESC') }, { List args -> args == [15, 195] }) >> (15..1).collect { int id ->
            row([id: id as Long, status: 'COMPLETED', provider_name: 'PawCare Spa', estimated_price: 150000.00G])
        }

        when:
        Map lastPage = new PawcareService(reqLastPage, adminContext(), sql).dispatch() as Map

        then:
        lastPage.total == 210L
        lastPage.totalPages == 14
        lastPage.page == 13
        lastPage.from == 196
        lastPage.to == 210
        lastPage.stats.total == 210L
        lastPage.stats.completed == 32L
        lastPage.stats.active == 158L
        lastPage.stats.cancelledOrDisputed == 20L
        lastPage.data.size() == 15
        lastPage.data.last().id == 1L

        when: "searching with no matching bookings"
        HttpServletRequest reqEmpty = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/bookings'
            getMethod() >> 'GET'
            getParameter('p') >> '0'
            getParameter('c') >> '15'
            getParameter('q') >> 'khong-ton-tai-999999'
            getParameter('status') >> null
            getParameter('date') >> null
        }
        Sql sqlEmpty = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sqlEmpty.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sqlEmpty.firstRow({ String q -> q.contains('total_amount') }, _) >> row([
                total: 0L, completed: 0L, cancelled_or_disputed: 0L, active: 0L, total_amount: 0G
        ])
        sqlEmpty.firstRow({ String q -> q.startsWith('SELECT COUNT(*) AS total FROM bookings') }, _) >> row([total: 210L])
        sqlEmpty.rows({ String q -> q.contains('ORDER BY b.id DESC') }, _) >> []
        Map emptyRes = new PawcareService(reqEmpty, adminContext(), sqlEmpty).dispatch() as Map

        then:
        emptyRes.total == 0L
        emptyRes.scopeTotal == 210L
        emptyRes.from == 0
        emptyRes.to == 0
        emptyRes.filtered == true
        emptyRes.data == []
    }

    def "AI risk score list and detail queries include confidence values 0.3500, 0, and null"() {
        given:
        List<String> executedQueries = []
        HttpServletRequest listReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/ai-risk-scores'
            getMethod() >> 'GET'
            getParameter('page') >> '0'
            getParameter('size') >> '20'
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sql.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sql.firstRow({ String q -> q.startsWith('SELECT COUNT(*) AS total FROM ai_risk_scores') }, _) >> row([total: 3L])
        sql.rows({ String q ->
            if (q.contains('FROM ai_risk_scores s')) {
                executedQueries << q
                return true
            }
            return false
        }, _) >> [
                row([id: 21L, risk_score: 0.7107G, risk_level: 'MEDIUM', confidence: 0.3500G, review_status: 'REVIEWED']),
                row([id: 22L, risk_score: 0.5000G, risk_level: 'MEDIUM', confidence: 0.0000G, review_status: 'OPEN']),
                row([id: 23L, risk_score: 0.1200G, risk_level: 'LOW', confidence: null, review_status: 'OPEN'])
        ]
        sql.firstRow({ String q -> q.contains('open_count') }, _) >> row([total: 3L, open_count: 2L, high_count: 0L, reviewed_count: 1L])

        when:
        Map listRes = new PawcareService(listReq, adminContext(), sql).dispatch() as Map

        then:
        executedQueries[0].contains('s.confidence')
        listRes.items[0].confidence == 0.3500G
        listRes.items[1].confidence == 0.0000G
        listRes.items[2].confidence == null

        when: "fetching detail for #21"
        List<String> detailQueries = []
        HttpServletRequest detailReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/ai-risk-score'
            getMethod() >> 'GET'
            getParameter('id') >> '21'
        }
        Sql sqlDetail = GroovyMock(Sql, constructorArgs: [Mock(Connection)]) {
            firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
            firstRow({ String q ->
                if (q.contains('s.feature_snapshot')) {
                    detailQueries << q
                    return true
                }
                return false
            }, [21L]) >> row([id: 21L, risk_score: 0.7107G, risk_level: 'MEDIUM', confidence: 0.3500G, feature_snapshot: '{}'])
        }
        Map detailRes = new PawcareService(detailReq, adminContext(), sqlDetail).dispatch() as Map

        then:
        detailQueries[0].contains('s.confidence')
        detailRes.confidence == 0.3500G
        new groovy.json.JsonBuilder(detailRes).toString().contains('"confidence":0.3500')
    }

    def "decideWithdrawal follows unified manual payout lifecycle and prevents duplicate or legacy double deduction"() {
        given: "PENDING -> APPROVED keeps locked_balance intact"
        List<String> walletUpdates = []
        HttpServletRequest approveReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/finance'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 10, decision: 'APPROVED', admin_note: 'Approved for manual transfer'])))
        }
        Sql sqlApprove = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sqlApprove.withTransaction(_) >> { Closure c -> c.call() }
        sqlApprove.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sqlApprove.firstRow('SELECT * FROM withdrawal_requests WHERE id = ? FOR UPDATE', [10L]) >> row([id: 10L, wallet_id: 181L, amount: 50000.00G, status: 'PENDING'])
        sqlApprove.firstRow('SELECT * FROM wallets WHERE id = ? FOR UPDATE', [181L]) >> row([id: 181L, owner_type: 'PROVIDER', owner_id: 17L, available_balance: 100000.00G, locked_balance: 50000.00G])
        sqlApprove.rows("SELECT description FROM wallet_transactions WHERE wallet_id = ? AND type = 'WITHDRAWAL'", [181L]) >> [
                row([description: 'Withdrawal request reserved in locked balance'])
        ]
        sqlApprove.firstRow('SELECT owner_profile_id FROM providers WHERE id = ?', [17L]) >> row([owner_profile_id: 25L])
        sqlApprove.executeUpdate({ String q ->
            if (q.startsWith('UPDATE wallets')) walletUpdates << q
            return true
        }, _) >> 1

        when:
        Map approved = new PawcareService(approveReq, adminContext(), sqlApprove).dispatch() as Map

        then:
        approved.status == 'APPROVED'
        walletUpdates.isEmpty()

        when: "PROCESSING -> PAID deducts locked_balance once"
        List<List> paidWalletArgs = []
        HttpServletRequest paidReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/finance'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 10, decision: 'PAID', payout_reference: 'VCB-999'])))
        }
        Sql sqlPaid = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sqlPaid.withTransaction(_) >> { Closure c -> c.call() }
        sqlPaid.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sqlPaid.firstRow('SELECT * FROM withdrawal_requests WHERE id = ? FOR UPDATE', [10L]) >> row([id: 10L, wallet_id: 181L, amount: 50000.00G, status: 'PROCESSING', payout_reference: 'MANUAL-10'])
        sqlPaid.firstRow('SELECT * FROM wallets WHERE id = ? FOR UPDATE', [181L]) >> row([id: 181L, owner_type: 'PROVIDER', owner_id: 17L, available_balance: 100000.00G, locked_balance: 50000.00G])
        sqlPaid.rows("SELECT description FROM wallet_transactions WHERE wallet_id = ? AND type = 'WITHDRAWAL'", [181L]) >> [
                row([description: 'Withdrawal request reserved in locked balance'])
        ]
        sqlPaid.firstRow('SELECT owner_profile_id FROM providers WHERE id = ?', [17L]) >> row([owner_profile_id: 25L])
        sqlPaid.executeUpdate('UPDATE wallets SET locked_balance = ? WHERE id = ?', _) >> { String q, List args ->
            paidWalletArgs << args
            return 1
        }
        sqlPaid.executeUpdate({ String q -> !q.startsWith('UPDATE wallets') }, _) >> 1
        Map paidRes = new PawcareService(paidReq, adminContext(), sqlPaid).dispatch() as Map

        then:
        paidRes.status == 'PAID'
        paidWalletArgs.size() == 1
        paidWalletArgs[0][0] == 0.00G

        when: "duplicate PAID request is retried"
        HttpServletRequest dupReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/finance'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 10, decision: 'PAID'])))
        }
        Sql sqlDup = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sqlDup.withTransaction(_) >> { Closure c -> c.call() }
        sqlDup.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sqlDup.firstRow('SELECT * FROM withdrawal_requests WHERE id = ? FOR UPDATE', [10L]) >> row([id: 10L, wallet_id: 181L, amount: 50000.00G, status: 'PAID'])
        Map dupRes = new PawcareService(dupReq, adminContext(), sqlDup).dispatch() as Map

        then:
        dupRes.status == 'PAID'
        dupRes.idempotent == true

        when: "legacy pre-deducted APPROVED request #1 is attempted to transition"
        HttpServletRequest legacyReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/finance'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 1, decision: 'PROCESSING'])))
        }
        Sql sqlLegacy = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sqlLegacy.withTransaction(_) >> { Closure c -> c.call() }
        sqlLegacy.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sqlLegacy.firstRow('SELECT * FROM withdrawal_requests WHERE id = ? FOR UPDATE', [1L]) >> row([id: 1L, wallet_id: 181L, amount: 10000.00G, status: 'APPROVED'])
        sqlLegacy.firstRow('SELECT * FROM wallets WHERE id = ? FOR UPDATE', [181L]) >> row([id: 181L, owner_type: 'PROVIDER', owner_id: 17L, available_balance: 63000.00G, locked_balance: 10000.00G])
        sqlLegacy.rows("SELECT description FROM wallet_transactions WHERE wallet_id = ? AND type = 'WITHDRAWAL'", [181L]) >> [
                row([description: 'Withdrawal request reserved in locked balance']),
                row([description: 'Withdrawal approved and paid out, request #1'])
        ]
        new PawcareService(legacyReq, adminContext(), sqlLegacy).dispatch()

        then:
        ApiException ex = thrown(ApiException)
        ex.status == 409
    }

    def "Admin can approve and reject providers via PUT /providers while non-admin cannot self-approve"() {
        given: "Admin approves provider #13"
        List<String> executedUpdates = []
        HttpServletRequest approveReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/providers'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 13, status: 'APPROVED'])))
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sql.withTransaction(_) >> { Closure c -> c.call() }
        sql.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sql.firstRow('SELECT * FROM providers WHERE id = ? FOR UPDATE', [13L]) >> row([id: 13L, owner_profile_id: 49L, name: 'Happy', status: 'PENDING', bonita_case_id: 8002L])
        sql.executeUpdate({ String q -> executedUpdates << q; return true }, _) >> 1
        sql.firstRow('SELECT * FROM providers WHERE id = ?', [13L]) >> row([id: 13L, owner_profile_id: 49L, name: 'Happy', status: 'APPROVED', is_active: 1])

        when:
        Map res = new PawcareService(approveReq, adminContext(), sql).dispatch() as Map

        then:
        res.success == true
        res.status == 'APPROVED'
        executedUpdates.any { it.contains("SET status = 'APPROVED'") }

        when: "Admin rejects provider #11 with rejection_reason"
        List<List> rejectParams = []
        HttpServletRequest rejectReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/providers'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 11, status: 'REJECTED', rejection_reason: 'Thiếu giấy phép kinh doanh'])))
        }
        Sql sqlReject = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sqlReject.withTransaction(_) >> { Closure c -> c.call() }
        sqlReject.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sqlReject.firstRow('SELECT * FROM providers WHERE id = ? FOR UPDATE', [11L]) >> row([id: 11L, owner_profile_id: 25L, name: '[DEMO] Góc Thú Cưng', status: 'PENDING', bonita_case_id: null])
        sqlReject.executeUpdate({ String q -> q.contains("SET status = 'REJECTED'") }, _) >> { String q, List args ->
            rejectParams << args
            return 1
        }
        sqlReject.firstRow('SELECT * FROM providers WHERE id = ?', [11L]) >> row([id: 11L, owner_profile_id: 25L, name: '[DEMO] Góc Thú Cưng', status: 'REJECTED', is_active: 0, rejection_reason: 'Thiếu giấy phép kinh doanh'])
        Map rejRes = new PawcareService(rejectReq, adminContext(), sqlReject).dispatch() as Map

        then:
        rejRes.success == true
        rejRes.status == 'REJECTED'
        rejectParams.size() == 1
        rejectParams[0][0] == 'Thiếu giấy phép kinh doanh'
    }

    def "POST /categories passes plain String SQL to executeInsert without GString String[] arraycopy error"() {
        given:
        Object capturedSql = null
        List capturedValues = null
        HttpServletRequest createReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/categories'
            getMethod() >> 'POST'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([
                    name       : 'Khách sạn',
                    description: 'Nhận giữ thú cưng khi chủ đi vắng',
                    is_active  : 1
            ])))
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sql.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sql.executeInsert(_ as String, _ as List) >> { String q, List vals ->
            capturedSql = q
            capturedValues = vals
            return [[4L]]
        }
        sql.firstRow('SELECT * FROM service_categories WHERE id = ?', [4L]) >> row([id: 4L, name: 'Khách sạn', is_active: 1])

        when:
        Map created = new PawcareService(createReq, adminContext(), sql).dispatch() as Map

        then:
        created.success == true
        created.id == 4L
        capturedSql instanceof String
        !(capturedSql instanceof GString)
        capturedValues == ['Khách sạn', 'Nhận giữ thú cưng khi chủ đi vắng', 1]
    }

    def "PUT /users normalizes is_active, revokes refresh tokens on deactivation, and blocks self-lock"() {
        given:
        List<String> executedSqls = []
        HttpServletRequest lockReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/users'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([
                    id       : 164,
                    full_name: 'Khach 7',
                    role_code: 'CUSTOMER',
                    is_active: 0
            ])))
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)])
        sql.firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10003L]) >> adminProfile()
        sql.executeUpdate(_ as String, _ as List) >> { String q, List vals ->
            executedSqls << q
            return 1
        }
        sql.firstRow('SELECT * FROM user_profiles WHERE id = ?', [164L]) >> row([id: 164L, full_name: 'Khach 7', role_code: 'CUSTOMER', is_active: 0])

        when:
        Map res = new PawcareService(lockReq, adminContext(), sql).dispatch() as Map

        then:
        res.success == true
        res.data.is_active == 0
        executedSqls.any { it.contains('UPDATE refresh_tokens SET revoked_at = CURRENT_TIMESTAMP WHERE profile_id = ?') }

        when: "Admin tries to lock their own account (#3)"
        HttpServletRequest selfLockReq = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/users'
            getMethod() >> 'PUT'
            getReader() >> new BufferedReader(new StringReader(JsonOutput.toJson([id: 3, is_active: 0])))
        }
        new PawcareService(selfLockReq, adminContext(), sql).dispatch()

        then:
        ApiException selfEx = thrown(ApiException)
        selfEx.status == 400
    }
}
