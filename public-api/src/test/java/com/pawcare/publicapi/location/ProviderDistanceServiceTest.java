package com.pawcare.publicapi.location;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.jdbc.core.JdbcTemplate;

class ProviderDistanceServiceTest {
    private JdbcTemplate db;
    private LocationService locations;
    private ProviderDistanceService service;

    @BeforeEach
    void setUp() {
        db = mock(JdbcTemplate.class);
        locations = mock(LocationService.class);
        service = new ProviderDistanceService(db, locations);
    }

    @Test
    void calculatesHaversineStraightLineDistanceAccurately() {
        // Ben Thanh Market (10.7725, 106.6980) to Landmark 81 (10.7950, 106.7218) ~ 3.61 km
        BigDecimal km = ProviderDistanceService.calculateStraightLineKm(
                new BigDecimal("10.7725"),
                new BigDecimal("106.6980"),
                new BigDecimal("10.7950"),
                new BigDecimal("106.7218"));
        assertTrue(km.compareTo(new BigDecimal("3.50")) >= 0 && km.compareTo(new BigDecimal("3.75")) <= 0);
        assertEquals(new BigDecimal("0.00"), ProviderDistanceService.calculateStraightLineKm(
                new BigDecimal("10.7725"), new BigDecimal("106.6980"),
                new BigDecimal("10.7725"), new BigDecimal("106.6980")));
    }

    @Test
    void computesMissingPairOnceAndPersistsOnlyDistanceWithoutCoordinates() {
        String custAddr = "12 Lê Lợi, Quận 1, TP.HCM";
        String provAddr = "88 Nguyễn Huệ, Quận 1, TP.HCM";
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(inv -> {
            String sql = inv.getArgument(0, String.class);
            if (sql.contains("FROM user_profiles")) {
                return List.of(Map.of("id", 11L, "address", custAddr));
            }
            if (sql.contains("FROM customer_provider_distances")) {
                return List.of();
            }
            if (sql.contains("FROM providers")) {
                return List.of(Map.of("id", 5L, "address", provAddr));
            }
            return List.of();
        });
        when(locations.geocodeTemporary(custAddr))
                .thenReturn(GeocodingResult.resolved(new BigDecimal("10.7725"), new BigDecimal("106.6980")));
        when(locations.geocodeTemporary(provAddr))
                .thenReturn(GeocodingResult.resolved(new BigDecimal("10.7745"), new BigDecimal("106.7035")));

        ProviderDistanceService.DistanceBatchResult result = service.resolveDistances(
                11L, List.of(Map.of("id", 5L, "address", provAddr)));

        assertEquals("RESOLVED", result.customerDistanceStatus());
        BigDecimal km = result.distances().get(5L);
        assertTrue(km != null && km.compareTo(BigDecimal.ZERO) > 0);

        ArgumentCaptor<String> sqlCaptor = ArgumentCaptor.forClass(String.class);
        verify(db).update(sqlCaptor.capture(), any(Object[].class));
        String upsertSql = sqlCaptor.getValue().toLowerCase();
        assertTrue(upsertSql.contains("customer_provider_distances"));
        assertTrue(!upsertSql.contains("latitude") && !upsertSql.contains("longitude"));
    }

    @Test
    void reusesCachedDistanceWithoutCallingGeocodingWhenAddressesUnchanged() {
        String custAddr = "12 Lê Lợi, Quận 1, TP.HCM";
        String provAddr = "88 Nguyễn Huệ, Quận 1, TP.HCM";
        String custHash = ProviderDistanceService.hashAddress(ProviderDistanceService.normalizeAddress(custAddr));
        String provHash = ProviderDistanceService.hashAddress(ProviderDistanceService.normalizeAddress(provAddr));

        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(inv -> {
            String sql = inv.getArgument(0, String.class);
            if (sql.contains("FROM user_profiles")) {
                return List.of(Map.of("id", 11L, "address", custAddr));
            }
            if (sql.contains("FROM customer_provider_distances")) {
                return List.of(Map.of(
                        "provider_id", 5L,
                        "distance_km", new BigDecimal("2.40"),
                        "status", "RESOLVED",
                        "customer_address_hash", custHash,
                        "provider_address_hash", provHash,
                        "cooldown_active", 0));
            }
            return List.of();
        });

        ProviderDistanceService.DistanceBatchResult result = service.resolveDistances(
                11L, List.of(Map.of("id", 5L, "address", provAddr)));

        assertEquals(new BigDecimal("2.40"), result.distances().get(5L));
        verify(locations, never()).geocodeTemporary(anyString());
        verify(db, never()).update(anyString(), any(Object[].class));
    }

    @Test
    void recalculatesOnlyNewOrChangedProviderWhenAnotherIsAlreadyCached() {
        String custAddr = "12 Lê Lợi, Quận 1, TP.HCM";
        String prov1Addr = "88 Nguyễn Huệ, Quận 1, TP.HCM";
        String prov2NewAddr = "200 Điện Biên Phủ, Quận 3, TP.HCM";
        String custHash = ProviderDistanceService.hashAddress(ProviderDistanceService.normalizeAddress(custAddr));
        String prov1Hash = ProviderDistanceService.hashAddress(ProviderDistanceService.normalizeAddress(prov1Addr));

        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(inv -> {
            String sql = inv.getArgument(0, String.class);
            if (sql.contains("FROM user_profiles")) {
                return List.of(Map.of("id", 11L, "address", custAddr));
            }
            if (sql.contains("FROM customer_provider_distances")) {
                return List.of(Map.of(
                        "provider_id", 1L,
                        "distance_km", new BigDecimal("0.65"),
                        "status", "RESOLVED",
                        "customer_address_hash", custHash,
                        "provider_address_hash", prov1Hash,
                        "cooldown_active", 0));
            }
            if (sql.contains("FROM providers")) {
                return List.of(Map.of("id", 2L, "address", prov2NewAddr));
            }
            return List.of();
        });
        when(locations.geocodeTemporary(custAddr))
                .thenReturn(GeocodingResult.resolved(new BigDecimal("10.7725"), new BigDecimal("106.6980")));
        when(locations.geocodeTemporary(prov2NewAddr))
                .thenReturn(GeocodingResult.resolved(new BigDecimal("10.7840"), new BigDecimal("106.6880")));

        ProviderDistanceService.DistanceBatchResult result = service.resolveDistances(
                11L,
                List.of(
                        Map.of("id", 1L, "address", prov1Addr),
                        Map.of("id", 2L, "address", prov2NewAddr)));

        assertEquals(new BigDecimal("0.65"), result.distances().get(1L));
        assertTrue(result.distances().get(2L) != null);
        verify(locations, never()).geocodeTemporary(prov1Addr);
        verify(locations, times(1)).geocodeTemporary(custAddr);
        verify(locations, times(1)).geocodeTemporary(prov2NewAddr);
    }

    @Test
    void doesNotOverwriteDatabaseWhenAddressChangedConcurrentlyDuringGeocoding() {
        AtomicReference<String> liveCustomerAddress = new AtomicReference<>("12 Lê Lợi, Quận 1, TP.HCM");
        String provAddr = "88 Nguyễn Huệ, Quận 1, TP.HCM";

        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(inv -> {
            String sql = inv.getArgument(0, String.class);
            if (sql.contains("FROM user_profiles")) {
                return List.of(Map.of("id", 11L, "address", liveCustomerAddress.get()));
            }
            if (sql.contains("FROM customer_provider_distances")) {
                return List.of();
            }
            if (sql.contains("FROM providers")) {
                return List.of(Map.of("id", 5L, "address", provAddr));
            }
            return List.of();
        });
        when(locations.geocodeTemporary("12 Lê Lợi, Quận 1, TP.HCM")).thenAnswer(inv -> {
            // Simulate concurrent customer address update while Mapbox call is in flight
            liveCustomerAddress.set("999 Xa Lộ Hà Nội, Thủ Đức, TP.HCM");
            return GeocodingResult.resolved(new BigDecimal("10.7725"), new BigDecimal("106.6980"));
        });
        when(locations.geocodeTemporary(provAddr))
                .thenReturn(GeocodingResult.resolved(new BigDecimal("10.7745"), new BigDecimal("106.7035")));

        service.resolveDistances(11L, List.of(Map.of("id", 5L, "address", provAddr)));

        // Must refuse to persist the stale address hash into customer_provider_distances
        verify(db, never()).update(anyString(), any(Object[].class));
    }

    @Test
    void handlesUnconfiguredOrFailedMapboxWithoutWritingFakeZeroDistance() {
        String custAddr = "12 Lê Lợi, Quận 1, TP.HCM";
        String provAddr = "88 Nguyễn Huệ, Quận 1, TP.HCM";
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(inv -> {
            String sql = inv.getArgument(0, String.class);
            if (sql.contains("FROM user_profiles")) return List.of(Map.of("id", 11L, "address", custAddr));
            if (sql.contains("FROM customer_provider_distances")) return new ArrayList<>();
            return List.of(Map.of("id", 5L, "address", provAddr));
        });
        when(locations.geocodeTemporary(custAddr))
                .thenReturn(GeocodingResult.failed("NOT_CONFIGURED", "Mapbox API key is not configured"));

        ProviderDistanceService.DistanceBatchResult result = service.resolveDistances(
                11L, List.of(Map.of("id", 5L, "address", provAddr)));

        assertEquals("GEOCODING_UNAVAILABLE", result.customerDistanceStatus());
        assertNull(result.distances().get(5L));
        verify(db, never()).update(anyString(), any(Object[].class));
    }
}
