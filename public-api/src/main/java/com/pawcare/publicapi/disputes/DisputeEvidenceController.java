package com.pawcare.publicapi.disputes;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.auth.CurrentUser;
import java.util.Map;
import org.springframework.http.*;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/v1")
public class DisputeEvidenceController {
    private final DisputeEvidenceService service;
    public DisputeEvidenceController(DisputeEvidenceService service) { this.service = service; }
    @GetMapping("/disputes/{id}")
    public Map<String,Object> detail(@CurrentUser CurrentPrincipal principal, @PathVariable long id) { return service.detail(principal,id); }
    @GetMapping("/bookings/{id}/dispute")
    public Map<String,Object> byBooking(@CurrentUser CurrentPrincipal principal, @PathVariable long id) { return service.byBooking(principal,id); }
    @PostMapping("/disputes/{id}/messages")
    public Map<String,Object> send(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @RequestBody Map<String,Object> body) { return service.send(principal,id,body); }
    @GetMapping("/disputes/attachments/{id}")
    public ResponseEntity<byte[]> attachment(@CurrentUser CurrentPrincipal principal, @PathVariable long id) {
        var file = service.attachment(principal,id);
        return ResponseEntity.ok().contentType(MediaType.parseMediaType(file.mediaType()))
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename(file.filename(), java.nio.charset.StandardCharsets.UTF_8).build().toString())
                .header(HttpHeaders.CACHE_CONTROL,"no-store").header("X-Content-Type-Options","nosniff").body(file.bytes());
    }
}
