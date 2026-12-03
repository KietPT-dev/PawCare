package com.pawcare.publicapi.chat;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.auth.CurrentUser;
import com.pawcare.publicapi.chat.dto.ConversationReportRequest;
import com.pawcare.publicapi.chat.dto.SendChatMessageRequest;
import com.pawcare.publicapi.chat.dto.UpdateConversationReportRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.validation.Valid;
import java.util.List;
import java.util.Map;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.bind.annotation.PutMapping;

@RestController
@RequestMapping("/api/v1")
public class ChatController {
    private final ChatService chat;
    public ChatController(ChatService chat) { this.chat = chat; }

    @PostMapping("/bookings/{bookingId}/conversation")
    public Map<String,Object> createOrGet(@CurrentUser CurrentPrincipal principal, @PathVariable long bookingId) { return chat.createOrGet(principal, bookingId); }
    @PostMapping("/providers/{providerId}/conversation")
    public Map<String,Object> createDirect(@CurrentUser CurrentPrincipal principal, @PathVariable long providerId) { return chat.createDirect(principal, providerId); }
    @GetMapping("/conversations")
    public List<Map<String,Object>> conversations(@CurrentUser CurrentPrincipal principal,
                                                  @RequestParam(defaultValue="0") int page,
                                                  @RequestParam(defaultValue="20") int size,
                                                  HttpServletResponse response) {
        if (response != null) {
            response.setHeader("X-Unread-Count", String.valueOf(chat.countUnreadMessages(principal)));
            response.setHeader("X-Page", String.valueOf(Math.max(page, 0)));
            response.setHeader("X-Page-Size", String.valueOf(Math.min(Math.max(size, 1), 100)));
        }
        return chat.list(principal, page, size);
    }
    @GetMapping("/conversations/unread-count")
    public Map<String,Object> unreadCount(@CurrentUser CurrentPrincipal principal) {
        return Map.of("unreadCount", chat.countUnreadMessages(principal));
    }
    @GetMapping("/conversations/{id}/messages")
    public List<Map<String,Object>> messages(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @RequestParam(required=false) Long beforeId, @RequestParam(defaultValue="50") int size) { return chat.messages(principal, id, beforeId, size); }
    @PostMapping("/conversations/{id}/messages")
    public Map<String,Object> send(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @Valid @RequestBody SendChatMessageRequest request) { return chat.send(principal, id, request); }
    @PostMapping("/conversations/{id}/read")
    public Map<String,Object> read(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @RequestBody(required=false) Map<String,Object> body) {
        Long lastReadMessageId = null;
        if (body != null && body.get("lastReadMessageId") != null) {
            try {
                lastReadMessageId = Long.parseLong(String.valueOf(body.get("lastReadMessageId")));
            } catch (NumberFormatException ignored) {}
        }
        return chat.markRead(principal, id, lastReadMessageId);
    }
    @PostMapping("/conversations/{id}/reports")
    public Map<String,Object> report(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @Valid @RequestBody ConversationReportRequest request) { return chat.report(principal, id, request); }
    @GetMapping("/admin/conversations/reports")
    public Map<String,Object> reports(@CurrentUser CurrentPrincipal principal, @RequestParam(required=false) String status, @RequestParam(defaultValue="0") int page, @RequestParam(defaultValue="20") int size) { return chat.reports(principal, status, page, size); }
    @PutMapping("/admin/conversations/reports/{id}")
    public Map<String,Object> updateReport(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @Valid @RequestBody UpdateConversationReportRequest request) { return chat.updateReport(principal, id, request); }
    @GetMapping("/admin/conversations/{id}/messages")
    public List<Map<String,Object>> reportedMessages(@CurrentUser CurrentPrincipal principal, @PathVariable long id, @RequestParam(required=false) Long beforeId, @RequestParam(defaultValue="50") int size) { return chat.reportedMessages(principal, id, beforeId, size); }
}
