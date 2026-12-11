package com.pawcare.publicapi.availability;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.auth.CurrentUser;
import com.pawcare.publicapi.provider.ProviderAccessGuard;
import com.pawcare.publicapi.web.ApiException;
import java.time.*;
import java.util.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/v1")
public class WeeklyAvailabilityController {
    private final JdbcTemplate db;
    private final ProviderAccessGuard guard;
    private final WeeklyAvailabilityService availability;
    public WeeklyAvailabilityController(JdbcTemplate db,ProviderAccessGuard guard,WeeklyAvailabilityService availability) { this.db=db; this.guard=guard; this.availability=availability; }
    private long provider(CurrentPrincipal principal) { return ((Number)guard.requireApprovedProvider(principal).get("id")).longValue(); }
    record Shift(Long staffId,Integer weekday,String startTime,String endTime,Boolean active) {}
    record Accepting(Boolean accepting) {}

    @GetMapping("/provider/weekly-availability")
    public List<Map<String,Object>> shifts(@CurrentUser CurrentPrincipal p) {
        return db.queryForList("SELECT id,staff_id,weekday,start_time,end_time,is_active FROM provider_weekly_availability WHERE provider_id=? ORDER BY weekday,start_time,id",provider(p));
    }
    @PostMapping("/provider/weekly-availability") @Transactional
    public Map<String,Object> add(@CurrentUser CurrentPrincipal p,@RequestBody Shift shift) {
        long id=provider(p); Map<String,Object> row=availability.provider(id,true);
        if (shift.weekday()==null || shift.weekday()<1 || shift.weekday()>7 || shift.startTime()==null || shift.endTime()==null) throw new ApiException(400,"weekday, startTime and endTime are required");
        LocalTime start,end;
        try { start=LocalTime.parse(shift.startTime()); end=LocalTime.parse(shift.endTime()); } catch(Exception e) { throw new ApiException(400,"Invalid time"); }
        if (!start.isBefore(end)) throw new ApiException(400,"endTime must follow startTime");
        boolean shop="SHOP".equals(row.get("provider_type"));
        if(shop!=(shift.staffId()!=null)) throw new ApiException(400,"Staff is required for shops and forbidden for individual providers");
        if(shop && db.queryForObject("SELECT COUNT(*) FROM staff WHERE id=? AND provider_id=? AND is_active=1",Integer.class,shift.staffId(),id)==0) throw new ApiException(400,"Invalid staff member");
        boolean active=shift.active()==null || shift.active();
        if(active && db.queryForObject("SELECT COUNT(*) FROM provider_weekly_availability WHERE provider_id=? AND staff_id <=> ? AND weekday=? AND is_active=1 AND start_time<? AND end_time>?",Integer.class,id,shift.staffId(),shift.weekday(),end.toString(),start.toString())>0) throw new ApiException(409,"Weekly shifts overlap");
        db.update("INSERT INTO provider_weekly_availability(provider_id,staff_id,weekday,start_time,end_time,is_active) VALUES(?,?,?,?,?,?)",id,shift.staffId(),shift.weekday(),start.toString(),end.toString(),active);
        return Map.of("id",db.queryForObject("SELECT LAST_INSERT_ID()",Long.class));
    }
    @DeleteMapping("/provider/weekly-availability/{id}") @Transactional
    public Map<String,Object> delete(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        long pid=provider(p); availability.provider(pid,true);
        if(db.update("DELETE FROM provider_weekly_availability WHERE id=? AND provider_id=?",id,pid)==0) throw new ApiException(404,"Shift not found");
        return Map.of("success",true);
    }
    @PutMapping("/provider/weekly-availability/{id}") @Transactional
    public Map<String,Object> update(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Shift shift) {
        long pid=provider(p); availability.provider(pid,true);
        if(db.queryForObject("SELECT COUNT(*) FROM provider_weekly_availability WHERE id=? AND provider_id=?",Integer.class,id,pid)==0) throw new ApiException(404,"Shift not found");
        db.update("DELETE FROM provider_weekly_availability WHERE id=? AND provider_id=?",id,pid);
        Map<String,Object> inserted=add(p,shift);
        db.update("UPDATE provider_weekly_availability SET id=? WHERE id=?",id,inserted.get("id"));
        return Map.of("id",id);
    }
    @PutMapping("/provider/accepting-bookings") @Transactional
    public Map<String,Object> accepting(@CurrentUser CurrentPrincipal p,@RequestBody Accepting body) {
        long id=provider(p); Map<String,Object> row=availability.provider(id,true);
        if(!"INDIVIDUAL".equals(row.get("provider_type"))) throw new ApiException(403,"Individual provider required");
        if(body.accepting()==null) throw new ApiException(400,"accepting is required");
        db.update("UPDATE providers SET accepting_bookings=? WHERE id=?",body.accepting(),id); return Map.of("accepting",body.accepting());
    }
    @GetMapping("/providers/{id}/booking-availability") @Transactional
    public Map<String,Object> slots(@PathVariable long id,@RequestParam long serviceId,@RequestParam String date,@RequestParam(required=false) Long staffId) {
        LocalDate day;
        try { day=LocalDate.parse(date); } catch(Exception e) { throw new ApiException(400,"date must use YYYY-MM-DD"); }
        var services=db.queryForList("SELECT duration_minutes FROM services WHERE id=? AND provider_id=? AND is_active=1",serviceId,id);
        if(services.isEmpty()) throw new ApiException(404,"Service not found");
        Map<String,Object> provider=availability.provider(id,true);
        Object active=provider.get("is_active");
        if(!"APPROVED".equals(provider.get("status")) || !(Boolean.TRUE.equals(active) || active instanceof Number n && n.intValue()!=0)) throw new ApiException(404,"Provider not found");
        var staff="SHOP".equals(provider.get("provider_type")) ? db.queryForList("SELECT id,full_name,skills FROM staff WHERE provider_id=? AND is_active=1 ORDER BY full_name",id) : List.<Map<String,Object>>of();
        int duration=((Number)services.get(0).get("duration_minutes")).intValue();
        List<String> result=new ArrayList<>();
        if(!"SHOP".equals(provider.get("provider_type")) || staffId!=null) {
            for(int minute=0;minute<24*60;minute+=30) {
                LocalDateTime start=day.atStartOfDay().plusMinutes(minute);
                try { availability.validate(id,staffId,start,duration,null); result.add(start.toString()); } catch(ApiException ignored) { }
            }
        }
        return Map.of("providerId",id,"providerType",provider.get("provider_type"),"acceptingBookings",provider.get("accepting_bookings"),"serviceId",serviceId,"durationMinutes",duration,"date",date,"timezone","Asia/Ho_Chi_Minh","availableStaff",staff,"slots",result);
    }
}
