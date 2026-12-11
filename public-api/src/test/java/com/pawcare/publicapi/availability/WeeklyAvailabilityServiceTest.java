package com.pawcare.publicapi.availability;

import com.pawcare.publicapi.web.ApiException;
import java.time.LocalDateTime;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

class WeeklyAvailabilityServiceTest {
    @Test void rejectsClosedProviderBeforeCheckingSchedule() {
        JdbcTemplate db=mock(JdbcTemplate.class);
        when(db.queryForList(anyString(), anyLong())).thenReturn(List.of(Map.of("status","APPROVED","is_active",1,"accepting_bookings",0,"provider_type","INDIVIDUAL")));
        var service=new WeeklyAvailabilityService(db);
        var error=assertThrows(ApiException.class, () -> service.validate(1,null,LocalDateTime.now(WeeklyAvailabilityService.ZONE).plusDays(1),30,null));
        assertEquals("PROVIDER_CLOSED",error.code());
        verify(db,never()).queryForObject(anyString(),eq(Integer.class),any(),any(),any(),any(),any());
    }
    @Test void shopRequiresStaff() {
        JdbcTemplate db=mock(JdbcTemplate.class);
        when(db.queryForList(anyString(), anyLong())).thenReturn(List.of(Map.of("status","APPROVED","is_active",1,"accepting_bookings",1,"provider_type","SHOP")));
        var service=new WeeklyAvailabilityService(db);
        assertThrows(ApiException.class, () -> service.validate(1,null,LocalDateTime.now(WeeklyAvailabilityService.ZONE).plusDays(1),30,null));
    }
}
