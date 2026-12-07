package com.pawcare.publicapi.location;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.math.BigDecimal;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

/** Optional production adapter. It is not created unless Mapbox is explicitly configured. */
@Component
@ConditionalOnProperty(name = "pawcare.geocoding.provider", havingValue = "MAPBOX")
public class MapboxGeocodingProvider implements GeocodingProvider {
    private final ObjectMapper json;
    private final HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build();
    private final String token;
    private final boolean temporary;

    public MapboxGeocodingProvider(ObjectMapper json, String token) {
        this(json, token, true);
    }

    @Autowired
    public MapboxGeocodingProvider(
            ObjectMapper json,
            @Value("${pawcare.geocoding.api-key:}") String token,
            @Value("${pawcare.geocoding.temporary:true}") boolean temporary) {
        this.json = json;
        this.token = token == null ? "" : token;
        this.temporary = temporary;
    }

    @Override
    public GeocodingResult geocode(String address) {
        return requestGeocode(address, !temporary);
    }

    @Override
    public GeocodingResult geocodeTemporary(String address) {
        return requestGeocode(address, false);
    }

    private GeocodingResult requestGeocode(String address, boolean permanent) {
        if (token.isBlank()) {
            return GeocodingResult.failed("NOT_CONFIGURED", "Mapbox API key is not configured");
        }
        if (address == null || address.isBlank()) {
            return GeocodingResult.failed("NOT_FOUND", "Address could not be geocoded");
        }
        try {
            String query = URLEncoder.encode(address.trim(), StandardCharsets.UTF_8);
            URI uri = URI.create(
                    "https://api.mapbox.com/search/geocode/v6/forward?q="
                            + query
                            + "&limit=1&permanent="
                            + permanent
                            + "&access_token="
                            + URLEncoder.encode(token, StandardCharsets.UTF_8));
            HttpRequest request = HttpRequest.newBuilder(uri).timeout(Duration.ofSeconds(10)).GET().build();
            HttpResponse<String> response = http.send(request, HttpResponse.BodyHandlers.ofString());
            if (response.statusCode() < 200 || response.statusCode() >= 300) {
                return GeocodingResult.failed("FAILED", "Mapbox geocoding request failed");
            }
            JsonNode coordinates = json.readTree(response.body())
                    .path("features")
                    .path(0)
                    .path("geometry")
                    .path("coordinates");
            if (!coordinates.isArray() || coordinates.size() < 2) {
                return GeocodingResult.failed("NOT_FOUND", "Address could not be geocoded");
            }
            double lng = coordinates.get(0).asDouble(Double.NaN);
            double lat = coordinates.get(1).asDouble(Double.NaN);
            if (!Double.isFinite(lat) || !Double.isFinite(lng) || lat < -90 || lat > 90 || lng < -180 || lng > 180) {
                return GeocodingResult.failed("FAILED", "Geocoding provider returned invalid coordinates");
            }
            return GeocodingResult.resolved(BigDecimal.valueOf(lat), BigDecimal.valueOf(lng));
        } catch (Exception ignored) {
            return GeocodingResult.failed("FAILED", "Geocoding provider is temporarily unavailable");
        }
    }
}
