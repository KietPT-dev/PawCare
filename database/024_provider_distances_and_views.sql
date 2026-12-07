-- Migration 024: Customer-provider straight-line distance cache (without storing
-- temporary Mapbox coordinates) and 24h-deduplicated provider detail view tracking.
-- Apply after 023_dispute_evidence.sql; preserves all existing data.

CREATE TABLE IF NOT EXISTS customer_provider_distances (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  customer_profile_id BIGINT UNSIGNED NOT NULL,
  provider_id BIGINT UNSIGNED NOT NULL,
  distance_km DECIMAL(8,2) NULL,
  status ENUM('RESOLVED', 'NOT_FOUND', 'FAILED', 'STALE') NOT NULL,
  customer_address_hash CHAR(64) NOT NULL,
  provider_address_hash CHAR(64) NOT NULL,
  calculated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  retry_after DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_customer_provider_distance (customer_profile_id, provider_id),
  KEY idx_cpd_customer_status_distance (customer_profile_id, status, distance_km, provider_id),
  KEY idx_cpd_provider (provider_id),
  CONSTRAINT chk_cpd_distance_non_negative CHECK (distance_km IS NULL OR distance_km >= 0),
  CONSTRAINT fk_cpd_customer_profile FOREIGN KEY (customer_profile_id) REFERENCES user_profiles(id) ON DELETE CASCADE,
  CONSTRAINT fk_cpd_provider FOREIGN KEY (provider_id) REFERENCES providers(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS provider_views (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  customer_profile_id BIGINT UNSIGNED NOT NULL,
  provider_id BIGINT UNSIGNED NOT NULL,
  view_count BIGINT UNSIGNED NOT NULL DEFAULT 1,
  first_viewed_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_counted_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_provider_views_customer_provider (customer_profile_id, provider_id),
  KEY idx_provider_views_provider_count (provider_id, view_count, last_counted_at),
  CONSTRAINT fk_provider_views_customer_profile FOREIGN KEY (customer_profile_id) REFERENCES user_profiles(id) ON DELETE CASCADE,
  CONSTRAINT fk_provider_views_provider FOREIGN KEY (provider_id) REFERENCES providers(id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
