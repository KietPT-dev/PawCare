package com.pawcare.publicapi.location;

public interface GeocodingProvider {
    GeocodingResult geocode(String address);

    default GeocodingResult geocodeTemporary(String address) {
        return geocode(address);
    }
}
