package com.pawcare.publicapi.disputes;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;
import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.audit.AuditService;
import com.pawcare.publicapi.notification.NotificationService;
import com.pawcare.publicapi.web.ApiException;
import java.util.*;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

class DisputeEvidenceServiceTest {
    JdbcTemplate db; AuditService audit; NotificationService notification; DisputeEvidenceService service;
    CurrentPrincipal customer=new CurrentPrincipal(10,"CUSTOMER",null), provider=new CurrentPrincipal(20,"PROVIDER",null), stranger=new CurrentPrincipal(30,"CUSTOMER",null);
    @BeforeEach void setup() {
        db=mock(JdbcTemplate.class); audit=mock(AuditService.class); notification=mock(NotificationService.class);
        service=new DisputeEvidenceService(db,audit,notification);
        when(db.queryForList(anyString(),any(Object[].class))).thenAnswer(i -> {
            String sql=i.getArgument(0);
            if(sql.startsWith("SELECT c.id")) return List.of(new HashMap<>(Map.of("id",1L,"booking_id",4L,"customer_profile_id",10L,"provider_profile_id",20L,"content","customer private", "status","OPEN","created_at","today")));
            if(sql.startsWith("SELECT a.filename")) return List.of(Map.of("filename","proof.pdf","media_type","application/pdf","content",new byte[]{1},"audience","CUSTOMER","complaint_id",1L));
            return new ArrayList<>();
        });
    }
    @Test void providerCannotDownloadCustomerEvidence() {
        assertEquals(403,assertThrows(ApiException.class,()->service.attachment(provider,12)).status());
        assertEquals(1,service.attachment(customer,12).bytes().length);
    }
    @Test void outsiderCannotReadComplaint() { assertEquals(403,assertThrows(ApiException.class,()->service.detail(stranger,1)).status()); }
    @Test void providerDoesNotSeeCustomerInitialComplaint() {
        var detail=service.detail(provider,1); assertFalse(detail.containsKey("content"));
        verify(db).queryForList(contains("m.audience=?"),eq(1L),eq("PROVIDER"));
    }
    @Test void invalidFileRejectedBeforeInsert() {
        var body=Map.<String,Object>of("content","proof","clientMessageId","one","attachments",List.of(Map.of("filename","x.pdf","data",Base64.getEncoder().encodeToString("not a pdf".getBytes()))));
        assertEquals(400,assertThrows(ApiException.class,()->service.send(customer,1,body)).status());
        verify(db,never()).update(startsWith("INSERT INTO dispute_messages"),any(Object[].class));
    }
    @Test void retryReusesExistingMessageWithoutSendingAgain() {
        var savedHash = new java.util.concurrent.atomic.AtomicReference<String>();
        when(db.queryForList(anyString(),any(Object[].class))).thenAnswer(i -> {
            String sql=i.getArgument(0);
            if(sql.startsWith("SELECT c.id")) return List.of(new HashMap<>(Map.of("id",1L,"booking_id",4L,"customer_profile_id",10L,"provider_profile_id",20L,"content","private","status","OPEN","created_at","today")));
            if(sql.startsWith("SELECT id,payload_hash") && savedHash.get()!=null) return List.of(Map.of("id",55L,"payload_hash",savedHash.get()));
            return new ArrayList<>();
        });
        when(db.update(startsWith("INSERT INTO dispute_messages"),any(Object[].class))).thenAnswer(i -> {
            savedHash.set((String)i.getArgument(8)); return 1;
        });
        when(db.queryForObject("SELECT LAST_INSERT_ID()",Long.class)).thenReturn(55L);
        var body=Map.<String,Object>of("content","proof","clientMessageId","one");
        assertEquals(false,service.send(customer,1,body).get("idempotent"));
        assertEquals(true,service.send(customer,1,body).get("idempotent"));
        assertEquals(409,assertThrows(ApiException.class,()->service.send(customer,1,Map.of("content","different","clientMessageId","one"))).status());
        verify(db,times(1)).update(startsWith("INSERT INTO dispute_messages"),any(Object[].class));
    }
    @Test void adminCanReadEitherSideEvidence() {
        var admin=new CurrentPrincipal(1,"ADMIN",null);
        assertEquals(1,service.attachment(admin,12).bytes().length);
        verify(audit).record(eq(1L),eq("DISPUTE_ATTACHMENT_VIEWED"),eq("DISPUTE_ATTACHMENT"),eq(12L),anyMap());
    }
    @Test void badBridgeTokenRejected() {
        var bridge=new DisputeBonitaBridgeController(service,db,"a".repeat(32));
        assertEquals(401,assertThrows(ApiException.class,()->bridge.detail("wrong",5,1)).status());
    }
}
