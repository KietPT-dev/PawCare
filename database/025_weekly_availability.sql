-- Weekly availability groundwork. Apply only together with the completed API.
-- Existing staff_schedules are preserved and are not converted into recurring shifts.
USE pawcare;

ALTER TABLE providers
  ADD COLUMN accepting_bookings TINYINT(1) NOT NULL DEFAULT 1;

ALTER TABLE bookings
  ADD COLUMN payment_hold_expires_at DATETIME NULL,
  ADD KEY idx_booking_payment_hold (status, payment_hold_expires_at);

-- A staff_id is required for SHOP and NULL for INDIVIDUAL; enforced by the API.
-- weekday: ISO 8601, Monday=1 ... Sunday=7. Intervals do not cross midnight.
CREATE TABLE provider_weekly_availability (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  provider_id BIGINT UNSIGNED NOT NULL,
  staff_id BIGINT UNSIGNED NULL,
  weekday TINYINT UNSIGNED NOT NULL,
  start_time TIME NOT NULL,
  end_time TIME NOT NULL,
  is_active TINYINT(1) NOT NULL DEFAULT 1,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_weekly_provider_staff_day (provider_id, staff_id, weekday, is_active),
  CONSTRAINT fk_weekly_provider FOREIGN KEY (provider_id) REFERENCES providers(id),
  CONSTRAINT fk_weekly_staff FOREIGN KEY (staff_id) REFERENCES staff(id),
  CONSTRAINT chk_weekly_day CHECK (weekday BETWEEN 1 AND 7),
  CONSTRAINT chk_weekly_time CHECK (start_time >= '00:00:00' AND end_time <= '23:59:59' AND end_time > start_time)
) ENGINE=InnoDB;
