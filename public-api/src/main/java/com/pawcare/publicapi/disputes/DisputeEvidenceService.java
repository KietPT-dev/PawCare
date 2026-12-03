package com.pawcare.publicapi.disputes;

import com.pawcare.publicapi.audit.AuditService;
import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.notification.NotificationService;
import com.pawcare.publicapi.web.ApiException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class DisputeEvidenceService {
    private static final int MAX_FILE = 2 * 1024 * 1024;
    private final JdbcTemplate db;
    private final AuditService audit;
    private final NotificationService notifications;
    public DisputeEvidenceService(JdbcTemplate db, AuditService audit, NotificationService notifications) {
        this.db=db; this.audit=audit; this.notifications=notifications;
    }
    public record FileData(String filename, String mediaType, byte[] bytes) {}
    private Map<String,Object> one(String sql, Object... args) {
        var rows=db.queryForList(sql,args); return rows.isEmpty()?null:rows.get(0);
    }
    private long number(Object value) { return ((Number)value).longValue(); }
    private Map<String,Object> complaint(long id) {
        var row=one("SELECT c.id,c.booking_id,c.customer_profile_id,c.provider_id,c.content,c.status,c.created_at,p.owner_profile_id provider_profile_id FROM complaints c JOIN providers p ON p.id=c.provider_id WHERE c.id=?",id);
        if(row==null) throw new ApiException(404,"Không tìm thấy hồ sơ tranh chấp");
        return row;
    }
    private String audience(CurrentPrincipal p, Map<String,Object> c) {
        if("ADMIN".equals(p.role())) return "ADMIN";
        if("CUSTOMER".equals(p.role()) && p.profileId()==number(c.get("customer_profile_id"))) return "CUSTOMER";
        if("PROVIDER".equals(p.role()) && p.profileId()==number(c.get("provider_profile_id"))) return "PROVIDER";
        throw new ApiException(403,"Không có quyền xem hồ sơ này");
    }
    public Map<String,Object> byBooking(CurrentPrincipal p,long bookingId) {
        // Pick latest complaint for the booking; existing complaints remain readable.
        var row=one("SELECT id FROM complaints WHERE booking_id=? ORDER BY id DESC LIMIT 1",bookingId);
        if(row==null) throw new ApiException(404,"Không tìm thấy hồ sơ tranh chấp");
        return detail(p,number(row.get("id")));
    }
    @Transactional
    public Map<String,Object> detail(CurrentPrincipal p,long id) {
        var c=complaint(id); String a=audience(p,c);
        var visible=new LinkedHashMap<String,Object>();
        visible.put("id",id); visible.put("bookingId",c.get("booking_id")); visible.put("status",c.get("status")); visible.put("createdAt",c.get("created_at"));
        if(!"PROVIDER".equals(a)) visible.put("content",c.get("content"));
        String filter="ADMIN".equals(a)?"":" AND m.audience=?";
        Object[] args="ADMIN".equals(a)?new Object[]{id}:new Object[]{id,a};
        var messages=db.queryForList("SELECT m.id,m.sender_profile_id AS senderProfileId,m.sender_role AS senderRole,m.audience,m.message_type AS messageType,m.content,m.created_at AS createdAt FROM dispute_messages m WHERE m.complaint_id=?"+filter+" ORDER BY m.id",args);
        for(var m:messages) m.put("attachments",db.queryForList("SELECT id,filename,media_type AS mediaType,byte_size AS byteSize FROM dispute_attachments WHERE message_id=? ORDER BY id",m.get("id")));
        var states="ADMIN".equals(a)?db.queryForList("SELECT audience,awaiting_response AS awaitingResponse FROM dispute_response_state WHERE complaint_id=?",id):db.queryForList("SELECT audience,awaiting_response AS awaitingResponse FROM dispute_response_state WHERE complaint_id=? AND audience=?",id,a);
        if("ADMIN".equals(a)) audit.record(p.profileId(),"DISPUTE_EVIDENCE_VIEWED","COMPLAINT",id,Map.of());
        visible.put("messages",messages); visible.put("responseStates",states); return visible;
    }
    @Transactional
    public Map<String,Object> send(CurrentPrincipal p,long id,Map<String,Object> body) {
        var c=complaint(id); String role=audience(p,c);
        if(!Set.of("OPEN","IN_PROGRESS").contains(String.valueOf(c.get("status")))) throw new ApiException(409,"Hồ sơ đã đóng");
        String content=string(body.get("content")), key=string(body.get("clientMessageId"));
        if(content.isBlank() || content.length()>5000 || key.isBlank() || key.length()>80) throw new ApiException(400,"Nội dung hoặc mã gửi không hợp lệ");
        String type="ADMIN".equals(role)?string(body.getOrDefault("messageType","MESSAGE")).toUpperCase(Locale.ROOT):"MESSAGE";
        if(!Set.of("MESSAGE","REQUEST").contains(type)) throw new ApiException(400,"Loại tin không hợp lệ");
        String target="ADMIN".equals(role)?string(body.get("audience")).toUpperCase(Locale.ROOT):role;
        if(!Set.of("CUSTOMER","PROVIDER","BOTH").contains(target) || (!"ADMIN".equals(role) && !role.equals(target))) throw new ApiException(400,"Đối tượng không hợp lệ");
        List<FileData> files=files(body.get("attachments"));
        String digest=hash(content+"\n"+type+"\n"+target+"\n"+filesDigest(files));
        List<String> targets="BOTH".equals(target)?List.of("CUSTOMER","PROVIDER"):List.of(target);
        List<Long> ids=new ArrayList<>(); boolean replay=true;
        for(String recipient:targets) {
            var existing=one("SELECT id,payload_hash FROM dispute_messages WHERE complaint_id=? AND sender_profile_id=? AND client_message_id=? AND audience=?",id,p.profileId(),key,recipient);
            if(existing!=null) { if(!digest.equals(existing.get("payload_hash"))) throw new ApiException(409,"Mã gửi đã được sử dụng cho nội dung khác"); ids.add(number(existing.get("id"))); continue; }
            try { db.update("INSERT INTO dispute_messages(complaint_id,sender_profile_id,sender_role,audience,message_type,content,client_message_id,payload_hash) VALUES(?,?,?,?,?,?,?,?)",id,p.profileId(),role,recipient,type,content,key,digest); }
            catch(DuplicateKeyException ex) { throw new ApiException(409,"Tin nhắn đang được xử lý, vui lòng thử lại"); }
            long mid=Objects.requireNonNull(db.queryForObject("SELECT LAST_INSERT_ID()",Long.class)); ids.add(mid); replay=false;
            for(var f:files) db.update("INSERT INTO dispute_attachments(message_id,filename,media_type,byte_size,content) VALUES(?,?,?,?,?)",mid,f.filename(),f.mediaType(),f.bytes().length,f.bytes());
            boolean awaiting="ADMIN".equals(role)&&"REQUEST".equals(type);
            if(awaiting || !"ADMIN".equals(role)) db.update("INSERT INTO dispute_response_state(complaint_id,audience,awaiting_response) VALUES(?,?,?) ON DUPLICATE KEY UPDATE awaiting_response=VALUES(awaiting_response)",id,recipient,awaiting);
            if("ADMIN".equals(role)) {
                long user=number(c.get("CUSTOMER".equals(recipient)?"customer_profile_id":"provider_profile_id"));
                notifications.notifyOnce(user,"Cập nhật tranh chấp","Admin đã gửi cập nhật về hồ sơ tranh chấp.","DISPUTE","COMPLAINT",id,"dispute-message:"+mid);
            } else {
                for (var admin : db.queryForList("SELECT id FROM user_profiles WHERE role_code='ADMIN' AND is_active=1")) {
                    notifications.notifyOnce(number(admin.get("id")),"Cập nhật tranh chấp","Có nội dung mới trong hồ sơ tranh chấp.","DISPUTE","COMPLAINT",id,"dispute-message:"+mid);
                }
            }
            audit.record(p.profileId(),"DISPUTE_MESSAGE_SENT","COMPLAINT",id,Map.of("messageId",mid,"audience",recipient,"type",type));
        }
        return Map.of("ids",ids,"idempotent",replay);
    }
    @Transactional
    public FileData attachment(CurrentPrincipal p,long id) {
        var row=one("SELECT a.filename,a.media_type,a.content,m.audience,m.complaint_id FROM dispute_attachments a JOIN dispute_messages m ON m.id=a.message_id WHERE a.id=?",id);
        if(row==null) throw new ApiException(404,"Không tìm thấy tệp");
        String role=audience(p,complaint(number(row.get("complaint_id"))));
        if(!"ADMIN".equals(role)&&!role.equals(row.get("audience"))) throw new ApiException(403,"Không có quyền xem tệp");
        audit.record(p.profileId(),"DISPUTE_ATTACHMENT_VIEWED","DISPUTE_ATTACHMENT",id,Map.of());
        return new FileData(String.valueOf(row.get("filename")),String.valueOf(row.get("media_type")),(byte[])row.get("content"));
    }
    private List<FileData> files(Object value) {
        if(value==null) return List.of(); if(!(value instanceof List<?> list)||list.size()>3) throw new ApiException(400,"Tối đa 3 tệp mỗi tin nhắn");
        var result=new ArrayList<FileData>();
        for(var item:list) {
            if(!(item instanceof Map<?,?> m)) throw new ApiException(400,"Tệp không hợp lệ");
            String name=string(m.get("filename")); String encoded=string(m.get("data"));
            if(name.isBlank()||name.length()>200||name.contains("/")||name.contains("\\")||name.chars().anyMatch(Character::isISOControl)||encoded.length()>((MAX_FILE+2)/3)*4) throw new ApiException(400,"Tên hoặc kích thước tệp không hợp lệ");
            byte[] bytes; try { bytes=Base64.getDecoder().decode(encoded); } catch(IllegalArgumentException e){throw new ApiException(400,"Dữ liệu tệp không hợp lệ");}
            if(bytes.length==0||bytes.length>MAX_FILE) throw new ApiException(400,"Tệp vượt giới hạn 2 MiB");
            String mime=detect(bytes); result.add(new FileData(name,mime,bytes));
        } return result;
    }
    private String detect(byte[] b) {
        if(b.length>=8 && b[0]==(byte)0x89&&b[1]==0x50&&b[2]==0x4e&&b[3]==0x47&&b[4]==0x0d&&b[5]==0x0a&&b[6]==0x1a&&b[7]==0x0a) return validImage(b,"image/png");
        if(b.length>=4 && b[0]==(byte)0xff&&b[1]==(byte)0xd8&&b[2]==(byte)0xff&&b[b.length-2]==(byte)0xff&&b[b.length-1]==(byte)0xd9) return validImage(b,"image/jpeg");
        if(b.length>=10 && new String(b,0,5,StandardCharsets.US_ASCII).equals("%PDF-") && new String(b,Math.max(0,b.length-1024),Math.min(b.length,1024),StandardCharsets.ISO_8859_1).contains("%%EOF")) return "application/pdf";
        throw new ApiException(400,"Chỉ chấp nhận PNG, JPEG hoặc PDF hợp lệ");
    }
    private String validImage(byte[] bytes,String mime) {
        try (var input=javax.imageio.ImageIO.createImageInputStream(new java.io.ByteArrayInputStream(bytes))) {
            var readers=javax.imageio.ImageIO.getImageReaders(input);
            if(!readers.hasNext()) throw new ApiException(400,"Ảnh không hợp lệ");
            var reader=readers.next();
            try { reader.setInput(input,true,true); int w=reader.getWidth(0),h=reader.getHeight(0);
                if(w<=0||h<=0||(long)w*h>25000000) throw new ApiException(400,"Kích thước ảnh không hợp lệ");
                if(reader.read(0)==null) throw new ApiException(400,"Ảnh không hợp lệ");
            } finally { reader.dispose(); }
            return mime;
        } catch(java.io.IOException | RuntimeException e) {
            if(e instanceof ApiException a) throw a;
            throw new ApiException(400,"Ảnh không hợp lệ");
        }
    }
    private String filesDigest(List<FileData> f) { var s=new StringBuilder(); for(var x:f) s.append(x.filename()).append(':').append(hash(Base64.getEncoder().encodeToString(x.bytes()))).append(';'); return s.toString(); }
    private String hash(String value) { try {return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8)));} catch(Exception e){throw new IllegalStateException(e);} }
    private String string(Object o) { return o==null?"":o.toString().trim(); }
}
