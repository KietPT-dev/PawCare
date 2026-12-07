package com.pawcare.publicapi.marketplace;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.web.ApiException;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

class ProviderViewServiceTest {
    private JdbcTemplate db;
    private ProviderViewService service;

    @BeforeEach
    void setUp() {
        db = mock(JdbcTemplate.class);
        service = new ProviderViewService(db);
    }

    @Test
    void countsFirstViewForApprovedActiveProvider() {
        when(db.queryForList(anyString(), any(Object[].class)))
                .thenReturn(List.of(Map.of("id", 8L, "owner_profile_id", 99L, "status", "APPROVED", "is_active", 1)));
        when(db.update(anyString(), any(Object[].class))).thenReturn(1);

        Map<String, Object> result = service.recordView(new CurrentPrincipal(11L, "CUSTOMER", "c@pawcare.vn"), 8L);

        assertEquals(true, result.get("success"));
        assertEquals(true, result.get("counted"));
        verify(db, times(1)).update(anyString(), any(Object[].class));
    }

    @Test
    void ignoresRepeatedViewWithin24Hours() {
        when(db.queryForList(anyString(), any(Object[].class)))
                .thenReturn(List.of(Map.of("id", 8L, "owner_profile_id", 99L, "status", "APPROVED", "is_active", 1)));
        // INSERT IGNORE returns 0 (existing pair), 24h conditional UPDATE returns 0 (still within 24h)
        when(db.update(anyString(), any(Object[].class))).thenReturn(0, 0);

        Map<String, Object> result = service.recordView(new CurrentPrincipal(11L, "CUSTOMER", "c@pawcare.vn"), 8L);

        assertEquals(true, result.get("success"));
        assertEquals(false, result.get("counted"));
        verify(db, times(2)).update(anyString(), any(Object[].class));
    }

    @Test
    void incrementsViewAfter24HoursElapsed() {
        when(db.queryForList(anyString(), any(Object[].class)))
                .thenReturn(List.of(Map.of("id", 8L, "owner_profile_id", 99L, "status", "APPROVED", "is_active", 1)));
        // INSERT IGNORE returns 0 (existing pair), 24h conditional UPDATE returns 1 (>= 24h elapsed)
        when(db.update(anyString(), any(Object[].class))).thenReturn(0, 1);

        Map<String, Object> result = service.recordView(new CurrentPrincipal(11L, "CUSTOMER", "c@pawcare.vn"), 8L);

        assertEquals(true, result.get("success"));
        assertEquals(true, result.get("counted"));
    }

    @Test
    void ignoresProviderOwnerViewingOwnFacility() {
        when(db.queryForList(anyString(), any(Object[].class)))
                .thenReturn(List.of(Map.of("id", 8L, "owner_profile_id", 22L, "status", "APPROVED", "is_active", 1)));

        Map<String, Object> result = service.recordView(new CurrentPrincipal(22L, "PROVIDER", "p@pawcare.vn"), 8L);

        assertEquals(false, result.get("counted"));
        assertEquals("SELF_VIEW", result.get("reason"));
        verify(db, never()).update(anyString(), any(Object[].class));
    }

    @Test
    void rejectsPendingOrInactiveOrMissingProvider() {
        when(db.queryForList(anyString(), any(Object[].class)))
                .thenReturn(List.of(Map.of("id", 8L, "owner_profile_id", 22L, "status", "PENDING", "is_active", 1)));

        ApiException err = assertThrows(
                ApiException.class,
                () -> service.recordView(new CurrentPrincipal(11L, "CUSTOMER", "c@pawcare.vn"), 8L));
        assertEquals(404, err.status());
        verify(db, never()).update(anyString(), any(Object[].class));
    }
}
