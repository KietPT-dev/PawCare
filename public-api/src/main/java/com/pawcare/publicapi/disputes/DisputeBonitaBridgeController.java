package com.pawcare.publicapi.disputes;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.web.ApiException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Base64;
import java.util.Map;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/v1/internal/bonita-disputes")
public class DisputeBonitaBridgeController {
    private final DisputeEvidenceService service;
    private final JdbcTemplate db;
    private final String token;
    public DisputeBonitaBridgeController(DisputeEvidenceService service, JdbcTemplate db,
            @Value("${PAWCARE_DISPUTE_BRIDGE_TOKEN:}") String token) { this.service=service; this.db=db; this.token=token; }
    private CurrentPrincipal principal(String supplied,long actor) {
        if(token.length()<32 || supplied==null || !MessageDigest.isEqual(token.getBytes(StandardCharsets.UTF_8),supplied.getBytes(StandardCharsets.UTF_8))) throw new ApiException(401,"Bridge authentication failed");
        if(db.queryForList("SELECT id FROM user_profiles WHERE id=? AND role_code='ADMIN' AND is_active=1",actor).isEmpty()) throw new ApiException(403,"Admin account required");
        return new CurrentPrincipal(actor,"ADMIN",null);
    }
    @GetMapping("/{id}")
    public Map<String,Object> detail(@RequestHeader(value="X-Pawcare-Dispute-Token",required=false) String token,@RequestHeader("X-Pawcare-Admin-Id") long actor,@PathVariable long id) { return service.detail(principal(token,actor),id); }
    @PostMapping("/{id}/messages")
    public Map<String,Object> send(@RequestHeader(value="X-Pawcare-Dispute-Token",required=false) String token,@RequestHeader("X-Pawcare-Admin-Id") long actor,@PathVariable long id,@RequestBody Map<String,Object> body) { return service.send(principal(token,actor),id,body); }
    @GetMapping("/attachments/{id}")
    public Map<String,Object> attachment(@RequestHeader(value="X-Pawcare-Dispute-Token",required=false) String token,@RequestHeader("X-Pawcare-Admin-Id") long actor,@PathVariable long id) {
        var f=service.attachment(principal(token,actor),id);
        return Map.of("filename",f.filename(),"mediaType",f.mediaType(),"data",Base64.getEncoder().encodeToString(f.bytes()));
    }
}
