package com.pawcare.publicapi.marketplace;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.bonita.BookingWorkflowOutbox;
import com.pawcare.publicapi.location.LocationService;
import com.pawcare.publicapi.location.ProviderDistanceService;
import com.pawcare.publicapi.marketplace.dto.BookingStatusRequest;
import com.pawcare.publicapi.marketplace.dto.ReviewReplyRequest;
import com.pawcare.publicapi.media.ProviderCoverService;
import com.pawcare.publicapi.provider.ProviderAccessGuard;
import com.pawcare.publicapi.wallet.WalletService;
import com.pawcare.publicapi.web.ApiException;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

class MarketplaceControllerTest {
    private JdbcTemplate db;
    private MarketplaceController controller;
    private WalletService wallets;
    private ProviderAccessGuard providerAccess;
    private ProviderDistanceService distances;
    private ProviderViewService providerViews;

    @BeforeEach
    void setUp() {
        db = mock(JdbcTemplate.class);
        wallets = mock(WalletService.class);
        providerAccess = mock(ProviderAccessGuard.class);
        distances = mock(ProviderDistanceService.class);
        providerViews = mock(ProviderViewService.class);
        when(providerAccess.requireApprovedProvider(any())).thenReturn(Map.of("id", 8L, "status", "APPROVED", "is_active", 1));
        controller = new MarketplaceController(
                db,
                wallets,
                mock(BookingWorkflowService.class),
                mock(BookingWorkflowOutbox.class),
                mock(LocationService.class),
                mock(ProviderCoverService.class),
                providerAccess,
                distances,
                providerViews);
    }

    @Test
    void providerCatalogueExposesVisibleReviewMetricsViewTotalsAndCreationTime() {
        when(db.queryForList(anyString(), any(Object[].class))).thenReturn(List.of());

        controller.providers(null);

        ArgumentCaptor<String> sql = ArgumentCaptor.forClass(String.class);
        verify(db).queryForList(sql.capture(), any(Object[].class));
        assertTrue(sql.getValue().contains("r.is_visible = 1"));
        assertTrue(sql.getValue().contains("review_count"));
        assertTrue(sql.getValue().contains("provider_views"));
        assertTrue(sql.getValue().contains("DATE_FORMAT(p.created_at"));
        assertTrue(sql.getValue().contains("p.cover_image_url"));
    }

    @Test
    void nearestCatalogueSortsAcrossFullSetBeforePaginationAndPlacesNullDistancesLast() {
        when(db.queryForList(anyString(), any(Object[].class))).thenReturn(List.of(
                Map.of("id", 1L, "name", "Shop Xa", "created_at", "2026-12-01T10:00:00"),
                Map.of("id", 2L, "name", "Shop Không Rõ", "created_at", "2026-12-05T10:00:00"),
                Map.of("id", 3L, "name", "Shop Gần Nhất", "created_at", "2026-11-20T10:00:00"),
                Map.of("id", 4L, "name", "Shop Trung Bình", "created_at", "2026-12-02T10:00:00")));
        when(distances.resolveDistances(anyLong(), any())).thenReturn(
                new ProviderDistanceService.DistanceBatchResult(
                        "RESOLVED",
                        Map.of(
                                1L, new BigDecimal("8.50"),
                                3L, new BigDecimal("1.20"),
                                4L, new BigDecimal("3.40"))));

        MockHttpServletRequest request = new MockHttpServletRequest();
        request.setAttribute("pawcare.principal", customer());
        MockHttpServletResponse response = new MockHttpServletResponse();

        List<Map<String, Object>> page0 = controller.providers(null, "NEAREST", 0, 2, request, response);
        List<Map<String, Object>> page1 = controller.providers(null, "NEAREST", 1, 2, request, response);

        assertEquals("private, no-store", response.getHeader("Cache-Control"));
        assertEquals(List.of(3L, 4L), page0.stream().map(r -> ((Number) r.get("id")).longValue()).toList());
        assertEquals(new BigDecimal("1.20"), page0.get(0).get("distance_km"));
        assertEquals(List.of(1L, 2L), page1.stream().map(r -> ((Number) r.get("id")).longValue()).toList());
        assertNull(page1.get(1).get("distance_km"));
    }

    @Test
    void unauthenticatedCatalogueStillWorksAndDoesNotLeakCustomerDistances() {
        when(db.queryForList(anyString(), any(Object[].class))).thenReturn(List.of(
                Map.of("id", 1L, "name", "Happy Pet", "created_at", "2026-12-01T10:00:00")));

        List<Map<String, Object>> rows = controller.providers(
                null, "NEAREST", 0, 20, new MockHttpServletRequest(), new MockHttpServletResponse());

        assertEquals(1, rows.size());
        assertNull(rows.get(0).get("distance_km"));
        verify(distances, never()).resolveDistances(anyLong(), any());
    }

    @Test
    void mostViewedProvidersRanksByViewsAndPadsWithZeroViewApprovedProviders() {
        when(db.queryForList(anyString(), any(Object[].class))).thenReturn(List.of(
                Map.of("id", 1L, "name", "Shop Chưa Xem", "view_count", 0L, "average_rating", 4.9, "created_at", "2026-12-01T10:00:00"),
                Map.of("id", 2L, "name", "Shop Xem Nhiều Nhất", "view_count", 15L, "last_viewed_at", "2026-12-07T09:00:00", "average_rating", 4.5, "created_at", "2026-11-01T10:00:00"),
                Map.of("id", 3L, "name", "Shop Xem Ít Hơn", "view_count", 4L, "last_viewed_at", "2026-12-06T09:00:00", "average_rating", 4.8, "created_at", "2026-11-15T10:00:00")));

        List<Map<String, Object>> ranked = controller.mostViewedProviders(
                0, 10, new MockHttpServletRequest(), new MockHttpServletResponse());

        assertEquals(List.of(2L, 3L, 1L), ranked.stream().map(r -> ((Number) r.get("id")).longValue()).toList());
        assertEquals(0L, ranked.get(2).get("view_count"));
    }

    @Test
    void marksOnlyCurrentUsersUnreadNotificationsAsRead() {
        when(db.update(anyString(), any(Object[].class))).thenReturn(3);
        when(db.queryForObject(anyString(), org.mockito.ArgumentMatchers.eq(Long.class), any(Object[].class))).thenReturn(0L);

        Map<String, Object> result = controller.readAll(customer());

        assertEquals(true, result.get("success"));
        assertEquals(3, result.get("updated"));
        assertEquals(0L, result.get("unreadCount"));
        verify(db).update(anyString(), any(Object[].class));
    }

    @Test
    void paginatedNotificationsExposeAuthoritativeUnreadHeader() {
        when(db.queryForObject(anyString(), org.mockito.ArgumentMatchers.eq(Long.class), any(Object[].class))).thenReturn(7L);
        when(db.queryForList(anyString(), any(Object[].class))).thenReturn(List.of(Map.of("id", 1L, "is_read", 0)));
        MockHttpServletResponse response = new MockHttpServletResponse();

        List<Map<String, Object>> page = controller.notifications(customer(), 0, 5, response);

        assertEquals(1, page.size());
        assertEquals("7", response.getHeader("X-Unread-Count"));
        assertEquals("0", response.getHeader("X-Page"));
        assertEquals("5", response.getHeader("X-Page-Size"));
    }

    @Test
    void providerCanReplyOnlyToOwnReview() {
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(invocation -> {
            String sql = invocation.getArgument(0, String.class);
            if (sql.startsWith("SELECT * FROM providers")) return List.of(Map.of("id", 8L));
            if (sql.startsWith("SELECT id,customer_profile_id")) return List.of(Map.of("id", 17L));
            if (sql.startsWith("SELECT id,provider_reply")) {
                return List.of(Map.of("id", 17L, "provider_reply", "Cảm ơn bạn"));
            }
            return List.of();
        });

        Map<String, Object> result = controller.replyToReview(provider(), 17L, new ReviewReplyRequest("  Cảm ơn bạn  "));

        assertEquals("Cảm ơn bạn", result.get("provider_reply"));
        verify(db).update(anyString(), any(Object[].class));
    }

    @Test
    void providerCannotReplyToAnotherProvidersReview() {
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(invocation -> {
            String sql = invocation.getArgument(0, String.class);
            return sql.startsWith("SELECT * FROM providers") ? List.of(Map.of("id", 8L)) : List.of();
        });

        ApiException error = assertThrows(ApiException.class,
                () -> controller.replyToReview(provider(), 17L, new ReviewReplyRequest("Cảm ơn")));

        assertEquals(404, error.status());
    }

    @Test
    void customerCanCancelPendingPaymentWithoutBlockingLateDeposit() {
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(invocation -> {
            String sql = invocation.getArgument(0, String.class);
            if (sql.startsWith("SELECT * FROM bookings")) {
                return List.of(Map.of("id", 77L, "status", "PENDING_PAYMENT", "customer_profile_id", 11L,
                        "provider_id", 8L));
            }
            return List.of();
        });

        Map<String, Object> result = controller.bookingStatus(customer(), 77L,
                new BookingStatusRequest("CANCELLED", "Đổi kế hoạch", null, "Khách huỷ trước khi thanh toán"));

        assertEquals("CANCELLED", result.get("status"));
        verify(wallets).releaseEscrowForBooking(77L, "customer cancelled booking");
        verify(db, never()).update("UPDATE payment_deposits SET status='CANCELLED' WHERE booking_id=? AND status='CREATED'", 77L);
    }

    private static CurrentPrincipal customer() {
        return new CurrentPrincipal(11L, "CUSTOMER", "customer@pawcare.test");
    }

    private static CurrentPrincipal provider() {
        return new CurrentPrincipal(22L, "PROVIDER", "provider@pawcare.test");
    }
}
