package com.pawcare.rest.api

import groovy.sql.GroovyRowResult
import groovy.sql.Sql
import org.bonitasoft.engine.api.APIClient
import org.bonitasoft.engine.api.IdentityAPI
import org.bonitasoft.engine.identity.UserMembership
import org.bonitasoft.engine.identity.UserMembershipCriterion
import org.bonitasoft.engine.session.APISession
import org.bonitasoft.web.extension.rest.RestAPIContext
import spock.lang.Specification

import java.sql.Connection
import javax.servlet.http.HttpServletRequest

class PawcareApiDisputeTest extends Specification {

    private static GroovyRowResult row(Map data) {
        return new GroovyRowResult(new LinkedHashMap(data))
    }

    def "page.properties registers dispute-evidence GET and POST routes in apiExtensions"() {
        given:
        Properties props = new Properties()
        getClass().classLoader.getResourceAsStream('page.properties').withCloseable { props.load(it) }
        List<String> extensions = props.getProperty('apiExtensions', '')
                .split(',')
                .collect { it.trim() }
                .findAll { !it.isEmpty() }

        expect:
        extensions.contains('pawcareDisputeEvidenceGet')
        extensions.contains('pawcareDisputeEvidencePost')
        props.getProperty('pawcareDisputeEvidenceGet.method') == 'GET'
        props.getProperty('pawcareDisputeEvidenceGet.pathTemplate') == 'dispute-evidence'
        props.getProperty('pawcareDisputeEvidenceGet.permissions') == 'pawcare_api'
        props.getProperty('pawcareDisputeEvidencePost.method') == 'POST'
        props.getProperty('pawcareDisputeEvidencePost.pathTemplate') == 'dispute-evidence'
        props.getProperty('pawcareDisputeEvidencePost.permissions') == 'pawcare_api'
    }

    def "non-admin account receives 403 on dispute-evidence endpoint"() {
        given:
        HttpServletRequest req = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/dispute-evidence'
            getMethod() >> 'GET'
            getParameter('mode') >> 'threads'
        }
        APISession session = Mock(APISession) {
            getUserId() >> 10001L
        }
        RestAPIContext ctx = Mock(RestAPIContext) {
            getApiSession() >> session
            getApiClient() >> null
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)]) {
            firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [10001L]) >> row([
                    id            : 1L,
                    bonita_user_id: 10001L,
                    role_code     : 'CUSTOMER',
                    is_active     : 1
            ])
        }

        when:
        new PawcareService(req, ctx, sql).dispatch()

        then:
        ApiException ex = thrown(ApiException)
        ex.status == 403
    }

    def "unmapped non-administrator Bonita user receives 403"() {
        given:
        HttpServletRequest req = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/dispute-evidence'
            getMethod() >> 'GET'
            getParameter('mode') >> 'threads'
        }
        APISession session = Mock(APISession) {
            getUserId() >> 22L
        }
        UserMembership custMembership = Mock(UserMembership) {
            getRoleName() >> 'Customer'
        }
        IdentityAPI identityAPI = Mock(IdentityAPI) {
            getUserMemberships(22L, 0, 100, UserMembershipCriterion.ROLE_NAME_ASC) >> [custMembership]
        }
        APIClient apiClient = Mock(APIClient) {
            getIdentityAPI() >> identityAPI
        }
        RestAPIContext ctx = Mock(RestAPIContext) {
            getApiSession() >> session
            getApiClient() >> apiClient
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)]) {
            firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [22L]) >> null
        }

        when:
        new PawcareService(req, ctx, sql).dispatch()

        then:
        ApiException ex = thrown(ApiException)
        ex.status == 403
    }

    def "Bonita Administrator profile resolves via ProfileAPI and isolates CUSTOMER vs PROVIDER thread queries"() {
        given:
        HttpServletRequest req = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/dispute-evidence'
            getMethod() >> 'GET'
            getParameter('mode') >> 'thread'
            getParameter('id') >> '7'
            getParameter('audience') >> 'CUSTOMER'
            getParameter('bookingId') >> null
        }
        APISession session = Mock(APISession) {
            getUserId() >> 4L
        }
        UserMembership adminMembership = Mock(UserMembership) {
            getRoleName() >> 'Administrator'
        }
        IdentityAPI identityAPI = Mock(IdentityAPI) {
            getUserMemberships(4L, 0, 100, UserMembershipCriterion.ROLE_NAME_ASC) >> [adminMembership]
        }
        APIClient apiClient = Mock(APIClient) {
            getIdentityAPI() >> identityAPI
        }
        RestAPIContext ctx = Mock(RestAPIContext) {
            getApiSession() >> session
            getApiClient() >> apiClient
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)]) {
            firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [4L]) >> null
            firstRow({ String q -> q.contains("WHERE role_code = 'ADMIN'") }) >> row([
                    id            : 3L,
                    bonita_user_id: 101L,
                    role_code     : 'ADMIN',
                    is_active     : 1
            ])
            firstRow({ String q -> q.contains('FROM complaints c') }, [7L]) >> row([
                    complaint_id       : 7L,
                    booking_id         : 99L,
                    customer_profile_id: 10L,
                    provider_id        : 5L,
                    provider_profile_id: 15L,
                    content            : 'Dịch vụ chưa hoàn tất',
                    complaint_status   : 'OPEN',
                    booking_status     : 'DISPUTED',
                    customer_name      : 'Nguyễn Văn Khách',
                    provider_name      : 'PawCare Spa',
                    escrow_amount      : 250000,
                    escrow_status      : 'ESCROW_HELD',
                    estimated_price    : 250000,
                    created_at         : '2026-12-06T10:00:00'
            ])
            rows({ String q -> q.contains('FROM dispute_messages m') && q.contains('m.audience = ?') }, [7L, 'CUSTOMER']) >> [
                    row([id: 501L, senderProfileId: 10L, senderRole: 'CUSTOMER', senderName: 'Nguyễn Văn Khách', audience: 'CUSTOMER', messageType: 'MESSAGE', content: 'Tôi gửi ảnh bằng chứng', createdAt: '2026-12-06T10:05:00'])
            ]
            rows({ String q -> q.contains('FROM dispute_attachments') }, [501L]) >> []
            firstRow('SELECT awaiting_response FROM dispute_response_state WHERE complaint_id = ? AND audience = ?', [7L, 'CUSTOMER']) >> row([awaiting_response: 0])
            firstRow({ String q -> q.contains('SELECT COUNT(*) AS cnt') }, [3L, 7L, 'CUSTOMER']) >> row([cnt: 1L])
        }

        when:
        Map result = new PawcareService(req, ctx, sql).dispatch()

        then:
        result.threadKey == '7:CUSTOMER'
        result.audience == 'CUSTOMER'
        result.contactName == 'Nguyễn Văn Khách'
        result.bookingId == 99L
        result.complaintId == 7L
        result.unreadCount == 1L
        result.messages.size() == 1
        result.messages[0].audience == 'CUSTOMER'
    }

    def "cross-audience attachment fetch is blocked with 403"() {
        given:
        HttpServletRequest req = Mock(HttpServletRequest) {
            getRequestURI() >> '/bonita/API/extension/dispute-evidence'
            getMethod() >> 'GET'
            getParameter('mode') >> 'attachment'
            getParameter('id') >> '42'
            getParameter('audience') >> 'CUSTOMER'
        }
        APISession session = Mock(APISession) {
            getUserId() >> 101L
        }
        RestAPIContext ctx = Mock(RestAPIContext) {
            getApiSession() >> session
            getApiClient() >> null
        }
        Sql sql = GroovyMock(Sql, constructorArgs: [Mock(Connection)]) {
            firstRow('SELECT * FROM user_profiles WHERE bonita_user_id = ? AND is_active = 1', [101L]) >> row([
                    id            : 3L,
                    bonita_user_id: 101L,
                    role_code     : 'ADMIN',
                    is_active     : 1
            ])
            firstRow({ String q -> q.contains('FROM dispute_attachments a') }, [42L]) >> row([
                    filename    : 'provider-proof.pdf',
                    media_type  : 'application/pdf',
                    content     : '%PDF-1.4\n%%EOF'.bytes,
                    audience    : 'PROVIDER',
                    complaint_id: 7L
            ])
            firstRow({ String q -> q.contains('FROM complaints c') }, [7L]) >> row([
                    complaint_id     : 7L,
                    booking_id       : 99L,
                    complaint_status : 'OPEN'
            ])
        }

        when:
        new PawcareService(req, ctx, sql).dispatch()

        then:
        ApiException ex = thrown(ApiException)
        ex.status == 403
    }
}
