package com.pawcare.publicapi.marketplace;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.web.ApiException;
import java.util.List;
import java.util.Map;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

/**
 * Records Customer detail views of approved, active Providers with a strict
 * 24-hour deduplication window per {@code (customer_profile_id, provider_id)}.
 */
@Service
public class ProviderViewService {
    private final JdbcTemplate db;

    public ProviderViewService(JdbcTemplate db) {
        this.db = db;
    }

    @Transactional
    public Map<String, Object> recordView(CurrentPrincipal principal, long providerId) {
        if (principal == null) {
            throw new ApiException(401, "Authentication required");
        }
        if (providerId <= 0) {
            throw new ApiException(404, "Provider not found");
        }
        List<Map<String, Object>> rows = db.queryForList(
                "SELECT id, owner_profile_id, status, is_active FROM providers WHERE id = ?",
                providerId);
        if (rows.isEmpty()) {
            throw new ApiException(404, "Provider not found");
        }
        Map<String, Object> provider = rows.get(0);
        String status = String.valueOf(provider.get("status"));
        boolean active = isTruthy(provider.get("is_active"));
        if (!"APPROVED".equals(status) || !active) {
            throw new ApiException(404, "Provider not found");
        }

        Object ownerObj = provider.get("owner_profile_id");
        long ownerProfileId = ownerObj instanceof Number n ? n.longValue() : -1L;
        if (ownerProfileId == principal.profileId()) {
            return Map.of("success", true, "counted", false, "reason", "SELF_VIEW");
        }
        if (!"CUSTOMER".equalsIgnoreCase(principal.role())) {
            return Map.of("success", true, "counted", false, "reason", "NON_CUSTOMER");
        }

        int inserted = db.update(
                """
                INSERT IGNORE INTO provider_views
                  (customer_profile_id, provider_id, view_count, first_viewed_at, last_counted_at)
                VALUES (?, ?, 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
                """,
                principal.profileId(),
                providerId);
        if (inserted > 0) {
            return Map.of("success", true, "counted", true);
        }

        int updated = db.update(
                """
                UPDATE provider_views
                SET view_count = view_count + 1,
                    last_counted_at = CURRENT_TIMESTAMP
                WHERE customer_profile_id = ?
                  AND provider_id = ?
                  AND last_counted_at <= DATE_SUB(CURRENT_TIMESTAMP, INTERVAL 24 HOUR)
                """,
                principal.profileId(),
                providerId);
        return Map.of("success", true, "counted", updated > 0);
    }

    private static boolean isTruthy(Object raw) {
        if (raw instanceof Boolean b) {
            return b;
        }
        if (raw instanceof Number n) {
            return n.intValue() != 0;
        }
        return raw != null && ("true".equalsIgnoreCase(raw.toString()) || "1".equals(raw.toString()));
    }
}
