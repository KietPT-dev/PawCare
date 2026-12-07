package com.pawcare.publicapi.location;

import java.util.Map;
import java.util.Optional;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class LocationService {
    private final JdbcTemplate db;
    private final Optional<GeocodingProvider> geocodingProvider;
    private final boolean temporary;

    public LocationService(JdbcTemplate db, ObjectProvider<GeocodingProvider> geocodingProvider) {
        this(db, geocodingProvider, true);
    }

    @Autowired
    public LocationService(
            JdbcTemplate db,
            ObjectProvider<GeocodingProvider> geocodingProvider,
            @Value("${pawcare.geocoding.temporary:true}") boolean temporary) {
        this.db = db;
        this.geocodingProvider = Optional.ofNullable(geocodingProvider == null ? null : geocodingProvider.getIfAvailable());
        this.temporary = temporary;
    }

    public boolean isTemporaryMode() {
        return temporary;
    }

    /**
     * Performs an on-demand temporary geocode (Mapbox permanent=false) in memory only.
     * Callers must never persist the returned latitude/longitude coordinates.
     */
    public GeocodingResult geocodeTemporary(String address) {
        if (address == null || address.isBlank()) {
            return GeocodingResult.failed("NOT_FOUND", "Address could not be geocoded");
        }
        return geocodingProvider
                .map(provider -> provider.geocodeTemporary(address))
                .orElseGet(() -> GeocodingResult.failed("NOT_CONFIGURED", "Geocoding provider is not configured"));
    }

    @Transactional
    public void queueCustomer(long profileId) {
        String nextStatus = temporary ? "NOT_REQUESTED" : "PENDING";
        db.update(
                "UPDATE user_profiles SET latitude=NULL,longitude=NULL,geocode_status=?,geocode_error=NULL,geocoded_at=NULL WHERE id=?",
                nextStatus,
                profileId);
        db.update(
                "UPDATE customer_provider_distances SET status='STALE', retry_after=NULL WHERE customer_profile_id=?",
                profileId);
    }

    @Transactional
    public void queueProvider(long providerId) {
        String nextStatus = temporary ? "NOT_REQUESTED" : "PENDING";
        db.update(
                "UPDATE providers SET latitude=NULL,longitude=NULL,geocode_status=?,geocode_error=NULL,geocoded_at=NULL WHERE id=?",
                nextStatus,
                providerId);
        db.update(
                "UPDATE customer_provider_distances SET status='STALE', retry_after=NULL WHERE provider_id=?",
                providerId);
    }

    @Scheduled(fixedDelayString = "${pawcare.geocoding.retry-delay-ms:60000}")
    public void geocodePending() {
        if (temporary) {
            return;
        }
        geocode("user_profiles", "id", "SELECT id,address FROM user_profiles WHERE geocode_status='PENDING' AND address IS NOT NULL ORDER BY updated_at LIMIT 25");
        geocode("providers", "id", "SELECT id,address FROM providers WHERE geocode_status='PENDING' AND address IS NOT NULL ORDER BY updated_at LIMIT 25");
    }

    private void geocode(String table, String idColumn, String query) {
        for (Map<String, Object> row : db.queryForList(query)) {
            long id = ((Number) row.get("id")).longValue();
            String address = String.valueOf(row.get("address"));
            GeocodingResult result = geocodingProvider
                    .map(provider -> provider.geocode(address))
                    .orElseGet(() -> GeocodingResult.failed("NOT_CONFIGURED", "Geocoding provider is not configured"));
            if ("RESOLVED".equals(result.status())) {
                db.update("UPDATE " + table + " SET latitude=?,longitude=?,geocode_status='RESOLVED',geocode_error=NULL,geocoded_at=CURRENT_TIMESTAMP WHERE " + idColumn + "=? AND geocode_status='PENDING'",
                        result.latitude(), result.longitude(), id);
            } else {
                db.update("UPDATE " + table + " SET geocode_status=?,geocode_error=?,geocoded_at=CURRENT_TIMESTAMP WHERE " + idColumn + "=? AND geocode_status='PENDING'",
                        result.status(), safeError(result.error()), id);
            }
        }
    }

    private String safeError(String value) {
        if (value == null) return null;
        return value.length() <= 500 ? value : value.substring(0, 500);
    }
}
