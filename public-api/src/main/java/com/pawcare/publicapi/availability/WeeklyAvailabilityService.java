package com.pawcare.publicapi.availability;

import com.pawcare.publicapi.web.ApiException;
import java.sql.Timestamp;
import java.time.*;
import java.util.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

/** Call validation under a transaction after locking the provider row. */
@Service
public class WeeklyAvailabilityService {
    public static final ZoneId ZONE = ZoneId.of("Asia/Ho_Chi_Minh");
    private final JdbcTemplate db;
    public WeeklyAvailabilityService(JdbcTemplate db) { this.db = db; }

    public Map<String,Object> provider(long id, boolean lock) {
        var rows = db.queryForList("SELECT id,provider_type,status,is_active,accepting_bookings FROM providers WHERE id=?" + (lock ? " FOR UPDATE" : ""), id);
        if (rows.isEmpty()) throw new ApiException(404, "Provider not found");
        return rows.get(0);
    }
    private boolean enabled(Object x) { return Boolean.TRUE.equals(x) || x instanceof Number n && n.intValue()!=0; }
    public void validate(long providerId, Long staffId, LocalDateTime start, int minutes, Long excludeBooking) {
        Map<String,Object> p = provider(providerId, true);
        if (!"APPROVED".equals(p.get("status")) || !enabled(p.get("is_active")) || !enabled(p.get("accepting_bookings")))
            throw new ApiException(409, "Provider is not accepting bookings", "PROVIDER_CLOSED", Map.of());
        boolean shop = "SHOP".equals(p.get("provider_type"));
        if (!shop && !"INDIVIDUAL".equals(p.get("provider_type"))) throw new ApiException(409, "Unsupported provider type");
        if (shop && staffId == null) throw new ApiException(400, "Please select a staff member");
        if (!shop && staffId != null) throw new ApiException(400, "Individual providers do not use staff");
        if (shop && db.queryForObject("SELECT COUNT(*) FROM staff WHERE id=? AND provider_id=? AND is_active=1", Integer.class, staffId, providerId)==0)
            throw new ApiException(400, "Staff member is not available at this provider");
        if (minutes <= 0 || !start.isAfter(LocalDateTime.now(ZONE))) throw new ApiException(400, "Booking time must be in the future");
        LocalDateTime end=start.plusMinutes(minutes);
        if (!start.toLocalDate().equals(end.toLocalDate())) throw new ApiException(409, "Booking must fit within one working day");
        Integer shifts=db.queryForObject("SELECT COUNT(*) FROM provider_weekly_availability WHERE provider_id=? AND staff_id <=> ? AND weekday=? AND is_active=1 AND start_time<=? AND end_time>=? FOR UPDATE",Integer.class,providerId,staffId,start.getDayOfWeek().getValue(),start.toLocalTime().toString(),end.toLocalTime().toString());
        if (shifts==null || shifts==0) throw new ApiException(409, "Requested time is outside working hours", "OUTSIDE_WORKING_HOURS", Map.of());
        Integer overlaps=db.queryForObject("SELECT COUNT(*) FROM bookings WHERE provider_id=? AND (? IS NULL OR id<>?) AND (? IS NULL OR staff_id=? OR staff_id IS NULL) AND (status IN ('PENDING_APPROVAL','PENDING','CONFIRMED','CHECKED_IN','IN_SERVICE') OR (status='PENDING_PAYMENT' AND (payment_hold_expires_at IS NULL OR payment_hold_expires_at>CURRENT_TIMESTAMP))) AND booking_start<? AND booking_end>? FOR UPDATE",Integer.class,providerId,excludeBooking,excludeBooking,staffId,staffId,Timestamp.valueOf(end),Timestamp.valueOf(start));
        if (overlaps!=null && overlaps>0) throw new ApiException(409,"This time has already been booked", "SLOT_TAKEN", Map.of());
    }
}
