package com.pawcare.publicapi.location;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

/**
 * Computes and caches straight-line Customer-to-Provider distances (in km)
 * using temporary geocoding results in memory only.
 *
 * <p>Compliance invariant: temporary latitude/longitude coordinates from Mapbox
 * are never written to any database table or log. Only {@code distance_km},
 * SHA-256 address hashes, status, and calculation timestamps are persisted.
 */
@Service
public class ProviderDistanceService {
    private static final double EARTH_RADIUS_KM = 6371.0;
    private static final String PLACEHOLDER_ADDRESS = "to be completed";

    public record DistanceBatchResult(String customerDistanceStatus, Map<Long, BigDecimal> distances) {}

    private record CachedDistanceRow(
            long providerId,
            BigDecimal distanceKm,
            String status,
            String customerAddressHash,
            String providerAddressHash,
            boolean cooldownActive) {}

    private record PendingProvider(long providerId, String rawAddress, String addressHash) {}

    private final JdbcTemplate db;
    private final LocationService locations;

    public ProviderDistanceService(JdbcTemplate db, LocationService locations) {
        this.db = db;
        this.locations = locations;
    }

    public DistanceBatchResult resolveDistances(long customerProfileId, List<Map<String, Object>> providers) {
        Map<String, Object> customer = loadCustomerAddressRow(customerProfileId);
        if (customer == null) {
            return new DistanceBatchResult("MISSING_CUSTOMER_ADDRESS", Map.of());
        }
        String customerRawAddress = extractAddress(customer);
        String customerNormalized = normalizeAddress(customerRawAddress);
        if (customerNormalized.isEmpty()) {
            return new DistanceBatchResult("MISSING_CUSTOMER_ADDRESS", Map.of());
        }
        if (providers == null || providers.isEmpty()) {
            return new DistanceBatchResult("RESOLVED", Map.of());
        }

        String customerHash = hashAddress(customerNormalized);
        Map<Long, CachedDistanceRow> cachedByProvider = loadCachedRows(customerProfileId);
        Map<Long, BigDecimal> resolved = new HashMap<>();
        List<PendingProvider> toCompute = new ArrayList<>();

        for (Map<String, Object> provider : providers) {
            long providerId = toLong(provider.get("id"));
            if (providerId <= 0) {
                continue;
            }
            String providerRaw = extractAddress(provider);
            String providerNormalized = normalizeAddress(providerRaw);
            if (providerNormalized.isEmpty()) {
                continue;
            }
            String providerHash = hashAddress(providerNormalized);
            CachedDistanceRow cached = cachedByProvider.get(providerId);
            boolean hashMatch = cached != null
                    && customerHash.equals(cached.customerAddressHash())
                    && providerHash.equals(cached.providerAddressHash());

            if (hashMatch && "RESOLVED".equals(cached.status()) && cached.distanceKm() != null) {
                resolved.put(providerId, cached.distanceKm());
            } else if (hashMatch
                    && ("NOT_FOUND".equals(cached.status()) || "FAILED".equals(cached.status()))
                    && cached.cooldownActive()) {
                // Keep distance_km = null during cooldown without hammering Mapbox.
            } else {
                toCompute.add(new PendingProvider(providerId, providerRaw, providerHash));
            }
        }

        if (toCompute.isEmpty()) {
            return new DistanceBatchResult("RESOLVED", resolved);
        }

        // Geocode the Customer's address at most once in memory for this batch.
        GeocodingResult customerGeo = locations.geocodeTemporary(customerRawAddress);
        if ("NOT_FOUND".equals(customerGeo.status())) {
            for (PendingProvider pending : toCompute) {
                upsertNotFoundIfCurrent(customerProfileId, customerHash, pending.providerId(), pending.addressHash());
            }
            return new DistanceBatchResult("CUSTOMER_ADDRESS_NOT_FOUND", resolved);
        }
        if (!"RESOLVED".equals(customerGeo.status()) || customerGeo.latitude() == null || customerGeo.longitude() == null) {
            if ("FAILED".equals(customerGeo.status())) {
                for (PendingProvider pending : toCompute) {
                    upsertTransientFailureIfCurrent(
                            customerProfileId, customerHash, pending.providerId(), pending.addressHash());
                }
            }
            return new DistanceBatchResult("GEOCODING_UNAVAILABLE", resolved);
        }

        Map<String, GeocodingResult> providerGeoCache = new HashMap<>();
        boolean hadProviderGeocodeFailure = false;
        for (PendingProvider pending : toCompute) {
            GeocodingResult providerGeo = providerGeoCache.computeIfAbsent(
                    pending.addressHash(), ignored -> locations.geocodeTemporary(pending.rawAddress()));
            if ("RESOLVED".equals(providerGeo.status())
                    && providerGeo.latitude() != null
                    && providerGeo.longitude() != null) {
                BigDecimal km = calculateStraightLineKm(
                        customerGeo.latitude(),
                        customerGeo.longitude(),
                        providerGeo.latitude(),
                        providerGeo.longitude());
                if (upsertResolvedIfCurrent(
                        customerProfileId, customerHash, pending.providerId(), pending.addressHash(), km)) {
                    resolved.put(pending.providerId(), km);
                } else {
                    resolved.put(pending.providerId(), km);
                }
            } else if ("NOT_FOUND".equals(providerGeo.status())) {
                upsertNotFoundIfCurrent(
                        customerProfileId, customerHash, pending.providerId(), pending.addressHash());
            } else {
                hadProviderGeocodeFailure = true;
                if ("FAILED".equals(providerGeo.status())) {
                    upsertTransientFailureIfCurrent(
                            customerProfileId, customerHash, pending.providerId(), pending.addressHash());
                }
            }
        }

        String batchStatus = hadProviderGeocodeFailure && resolved.isEmpty() ? "GEOCODING_UNAVAILABLE" : "RESOLVED";
        return new DistanceBatchResult(batchStatus, resolved);
    }

    /**
     * Reads already-cached valid distances from MySQL without triggering any Mapbox calls.
     */
    public Map<Long, BigDecimal> readCachedDistances(long customerProfileId, List<Map<String, Object>> providers) {
        if (providers == null || providers.isEmpty()) {
            return Map.of();
        }
        Map<String, Object> customer = loadCustomerAddressRow(customerProfileId);
        if (customer == null) {
            return Map.of();
        }
        String customerNormalized = normalizeAddress(extractAddress(customer));
        if (customerNormalized.isEmpty()) {
            return Map.of();
        }
        String customerHash = hashAddress(customerNormalized);
        Map<Long, CachedDistanceRow> cachedByProvider = loadCachedRows(customerProfileId);
        Map<Long, BigDecimal> resolved = new HashMap<>();
        for (Map<String, Object> provider : providers) {
            long providerId = toLong(provider.get("id"));
            String providerNormalized = normalizeAddress(extractAddress(provider));
            if (providerId <= 0 || providerNormalized.isEmpty()) {
                continue;
            }
            String providerHash = hashAddress(providerNormalized);
            CachedDistanceRow cached = cachedByProvider.get(providerId);
            if (cached != null
                    && "RESOLVED".equals(cached.status())
                    && cached.distanceKm() != null
                    && customerHash.equals(cached.customerAddressHash())
                    && providerHash.equals(cached.providerAddressHash())) {
                resolved.put(providerId, cached.distanceKm());
            }
        }
        return resolved;
    }

    public static BigDecimal calculateStraightLineKm(
            BigDecimal lat1, BigDecimal lon1, BigDecimal lat2, BigDecimal lon2) {
        double phi1 = Math.toRadians(lat1.doubleValue());
        double phi2 = Math.toRadians(lat2.doubleValue());
        double deltaPhi = Math.toRadians(lat2.doubleValue() - lat1.doubleValue());
        double deltaLambda = Math.toRadians(lon2.doubleValue() - lon1.doubleValue());

        double sinHalfPhi = Math.sin(deltaPhi / 2.0);
        double sinHalfLambda = Math.sin(deltaLambda / 2.0);
        double a = sinHalfPhi * sinHalfPhi
                + Math.cos(phi1) * Math.cos(phi2) * sinHalfLambda * sinHalfLambda;
        double clampedA = Math.min(1.0, Math.max(0.0, a));
        double c = 2.0 * Math.asin(Math.sqrt(clampedA));
        double distanceKm = Math.max(0.0, EARTH_RADIUS_KM * c);
        return BigDecimal.valueOf(distanceKm).setScale(2, RoundingMode.HALF_UP);
    }

    public static String extractAddress(Map<String, Object> row) {
        if (row == null) {
            return "";
        }
        String direct = stringVal(row.get("address"));
        if (!direct.isEmpty() && !PLACEHOLDER_ADDRESS.equalsIgnoreCase(direct)) {
            return direct;
        }
        String joined = Stream.of(
                        stringVal(row.get("address_line1")),
                        stringVal(row.get("ward")),
                        stringVal(row.get("district")),
                        stringVal(row.get("province")))
                .filter(part -> !part.isEmpty())
                .collect(Collectors.joining(", "));
        if (PLACEHOLDER_ADDRESS.equalsIgnoreCase(joined)) {
            return "";
        }
        return joined;
    }

    public static String normalizeAddress(String raw) {
        if (raw == null) {
            return "";
        }
        String normalized = Normalizer.normalize(raw, Normalizer.Form.NFC)
                .trim()
                .replaceAll("\\s+", " ")
                .toLowerCase(Locale.ROOT);
        if (normalized.isEmpty() || PLACEHOLDER_ADDRESS.equals(normalized)) {
            return "";
        }
        return normalized;
    }

    public static String hashAddress(String normalizedAddress) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] bytes = digest.digest(normalizedAddress.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(bytes);
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("SHA-256 unavailable", e);
        }
    }

    private Map<String, Object> loadCustomerAddressRow(long customerProfileId) {
        List<Map<String, Object>> rows = db.queryForList(
                "SELECT id, address, address_line1, ward, district, province FROM user_profiles WHERE id=? AND role_code='CUSTOMER' AND is_active=1",
                customerProfileId);
        return rows.isEmpty() ? null : rows.get(0);
    }

    private Map<Long, CachedDistanceRow> loadCachedRows(long customerProfileId) {
        List<Map<String, Object>> rows = db.queryForList(
                """
                SELECT provider_id,
                       distance_km,
                       status,
                       customer_address_hash,
                       provider_address_hash,
                       (retry_after IS NOT NULL AND retry_after > CURRENT_TIMESTAMP) AS cooldown_active
                FROM customer_provider_distances
                WHERE customer_profile_id = ?
                """,
                customerProfileId);
        Map<Long, CachedDistanceRow> map = new HashMap<>();
        for (Map<String, Object> row : rows) {
            long providerId = toLong(row.get("provider_id"));
            if (providerId <= 0) {
                continue;
            }
            BigDecimal distance = toBigDecimal(row.get("distance_km"));
            if (distance != null && distance.signum() < 0) {
                distance = null;
            }
            map.put(
                    providerId,
                    new CachedDistanceRow(
                            providerId,
                            distance,
                            stringVal(row.get("status")),
                            stringVal(row.get("customer_address_hash")),
                            stringVal(row.get("provider_address_hash")),
                            isTruthy(row.get("cooldown_active"))));
        }
        return map;
    }

    /**
     * Prevents a slower concurrent request that geocoded an outdated address from
     * overwriting a newer address's distance record.
     */
    private boolean isCurrentAddressPair(
            long customerProfileId, String expectedCustomerHash, long providerId, String expectedProviderHash) {
        Map<String, Object> liveCustomer = loadCustomerAddressRow(customerProfileId);
        if (liveCustomer == null) {
            return false;
        }
        String liveCustNorm = normalizeAddress(extractAddress(liveCustomer));
        if (liveCustNorm.isEmpty() || !Objects.equals(expectedCustomerHash, hashAddress(liveCustNorm))) {
            return false;
        }
        List<Map<String, Object>> providerRows = db.queryForList(
                "SELECT id, address, address_line1, ward, district, province FROM providers WHERE id=?",
                providerId);
        if (providerRows.isEmpty()) {
            return false;
        }
        String liveProvNorm = normalizeAddress(extractAddress(providerRows.get(0)));
        return !liveProvNorm.isEmpty() && Objects.equals(expectedProviderHash, hashAddress(liveProvNorm));
    }

    private boolean upsertResolvedIfCurrent(
            long customerProfileId,
            String customerHash,
            long providerId,
            String providerHash,
            BigDecimal distanceKm) {
        if (distanceKm == null || distanceKm.signum() < 0) {
            return false;
        }
        if (!isCurrentAddressPair(customerProfileId, customerHash, providerId, providerHash)) {
            return false;
        }
        db.update(
                """
                INSERT INTO customer_provider_distances
                  (customer_profile_id, provider_id, distance_km, status, customer_address_hash, provider_address_hash, calculated_at, retry_after)
                VALUES (?, ?, ?, 'RESOLVED', ?, ?, CURRENT_TIMESTAMP, NULL)
                ON DUPLICATE KEY UPDATE
                  distance_km = VALUES(distance_km),
                  status = 'RESOLVED',
                  customer_address_hash = VALUES(customer_address_hash),
                  provider_address_hash = VALUES(provider_address_hash),
                  calculated_at = CURRENT_TIMESTAMP,
                  retry_after = NULL
                """,
                customerProfileId,
                providerId,
                distanceKm,
                customerHash,
                providerHash);
        return true;
    }

    private void upsertNotFoundIfCurrent(
            long customerProfileId, String customerHash, long providerId, String providerHash) {
        if (!isCurrentAddressPair(customerProfileId, customerHash, providerId, providerHash)) {
            return;
        }
        db.update(
                """
                INSERT INTO customer_provider_distances
                  (customer_profile_id, provider_id, distance_km, status, customer_address_hash, provider_address_hash, calculated_at, retry_after)
                VALUES (?, ?, NULL, 'NOT_FOUND', ?, ?, CURRENT_TIMESTAMP, DATE_ADD(CURRENT_TIMESTAMP, INTERVAL 6 HOUR))
                ON DUPLICATE KEY UPDATE
                  distance_km = NULL,
                  status = 'NOT_FOUND',
                  customer_address_hash = VALUES(customer_address_hash),
                  provider_address_hash = VALUES(provider_address_hash),
                  calculated_at = CURRENT_TIMESTAMP,
                  retry_after = DATE_ADD(CURRENT_TIMESTAMP, INTERVAL 6 HOUR)
                """,
                customerProfileId,
                providerId,
                customerHash,
                providerHash);
    }

    private void upsertTransientFailureIfCurrent(
            long customerProfileId, String customerHash, long providerId, String providerHash) {
        if (!isCurrentAddressPair(customerProfileId, customerHash, providerId, providerHash)) {
            return;
        }
        // Never clobber an already-RESOLVED record for the exact same address hashes.
        db.update(
                """
                INSERT INTO customer_provider_distances
                  (customer_profile_id, provider_id, distance_km, status, customer_address_hash, provider_address_hash, calculated_at, retry_after)
                VALUES (?, ?, NULL, 'FAILED', ?, ?, CURRENT_TIMESTAMP, DATE_ADD(CURRENT_TIMESTAMP, INTERVAL 60 SECOND))
                ON DUPLICATE KEY UPDATE
                  distance_km = IF(status = 'RESOLVED'
                                   AND customer_address_hash = VALUES(customer_address_hash)
                                   AND provider_address_hash = VALUES(provider_address_hash),
                                   distance_km, NULL),
                  status = IF(status = 'RESOLVED'
                              AND customer_address_hash = VALUES(customer_address_hash)
                              AND provider_address_hash = VALUES(provider_address_hash),
                              status, 'FAILED'),
                  retry_after = IF(status = 'RESOLVED'
                                   AND customer_address_hash = VALUES(customer_address_hash)
                                   AND provider_address_hash = VALUES(provider_address_hash),
                                   NULL, DATE_ADD(CURRENT_TIMESTAMP, INTERVAL 60 SECOND)),
                  customer_address_hash = VALUES(customer_address_hash),
                  provider_address_hash = VALUES(provider_address_hash),
                  calculated_at = IF(status = 'RESOLVED'
                                     AND customer_address_hash = VALUES(customer_address_hash)
                                     AND provider_address_hash = VALUES(provider_address_hash),
                                     calculated_at, CURRENT_TIMESTAMP)
                """,
                customerProfileId,
                providerId,
                customerHash,
                providerHash);
    }

    private static String stringVal(Object raw) {
        return raw == null ? "" : raw.toString().trim();
    }

    private static long toLong(Object raw) {
        if (raw instanceof Number n) {
            return n.longValue();
        }
        if (raw == null) {
            return 0L;
        }
        try {
            return Long.parseLong(raw.toString().trim());
        } catch (NumberFormatException e) {
            return 0L;
        }
    }

    private static BigDecimal toBigDecimal(Object raw) {
        if (raw == null) {
            return null;
        }
        if (raw instanceof BigDecimal bd) {
            return bd.setScale(2, RoundingMode.HALF_UP);
        }
        if (raw instanceof Number n) {
            return BigDecimal.valueOf(n.doubleValue()).setScale(2, RoundingMode.HALF_UP);
        }
        try {
            return new BigDecimal(raw.toString().trim()).setScale(2, RoundingMode.HALF_UP);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static boolean isTruthy(Object raw) {
        if (raw instanceof Boolean b) {
            return b;
        }
        if (raw instanceof Number n) {
            return n.intValue() != 0;
        }
        return "true".equalsIgnoreCase(stringVal(raw)) || "1".equals(stringVal(raw));
    }
}
