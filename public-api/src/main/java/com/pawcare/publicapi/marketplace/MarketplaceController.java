package com.pawcare.publicapi.marketplace;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.auth.CurrentUser;
import com.pawcare.publicapi.bonita.BookingWorkflowEvent;
import com.pawcare.publicapi.bonita.BookingWorkflowOutbox;
import com.pawcare.publicapi.marketplace.dto.BookingStatusRequest;
import com.pawcare.publicapi.marketplace.dto.CreateBookingRequest;
import com.pawcare.publicapi.marketplace.dto.DisputeRequest;
import com.pawcare.publicapi.marketplace.dto.ReviewReplyRequest;
import com.pawcare.publicapi.wallet.PaymentMethod;
import com.pawcare.publicapi.wallet.WalletService;
import com.pawcare.publicapi.location.LocationService;
import com.pawcare.publicapi.media.ProviderCoverService;
import com.pawcare.publicapi.provider.ProviderAccessGuard;
import com.pawcare.publicapi.web.ApiException;
import java.math.BigDecimal;
import java.time.LocalDateTime;
import java.time.format.DateTimeParseException;
import java.util.*;
import jakarta.validation.Valid;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

@RestController
@RequestMapping("/api/v1")
public class MarketplaceController {
    private final JdbcTemplate db;
    private final WalletService wallets;
    private final BookingWorkflowService workflow;
    private final BookingWorkflowOutbox workflowOutbox;
    private final LocationService locations;
    private final ProviderCoverService covers;
    private final ProviderAccessGuard providerAccess;
    public MarketplaceController(JdbcTemplate db, WalletService wallets, BookingWorkflowService workflow, BookingWorkflowOutbox workflowOutbox,
                                 LocationService locations, ProviderCoverService covers, ProviderAccessGuard providerAccess) {
        this.db = db;
        this.wallets = wallets;
        this.workflow = workflow;
        this.workflowOutbox = workflowOutbox;
        this.locations = locations;
        this.covers = covers;
        this.providerAccess = providerAccess;
    }

    // Public catalogue --------------------------------------------------------
    @GetMapping("/providers")
    public List<Map<String,Object>> providers(@RequestParam(required=false) String status,
                                               @RequestParam(defaultValue="DEFAULT") String sort,
                                               @RequestParam(defaultValue="0") int page,
                                               @RequestParam(defaultValue="20") int size,
                                               HttpServletRequest request, HttpServletResponse response) {
        CurrentPrincipal principal = request == null ? null : (CurrentPrincipal) request.getAttribute("pawcare.principal");
        List<Map<String,Object>> result = providerCatalogue(status, sort, page, size, principal);
        response.setHeader("X-Page", String.valueOf(Math.max(page, 0)));
        response.setHeader("X-Page-Size", String.valueOf(Math.min(Math.max(size, 1), 100)));
        return result;
    }

    /** Backward-compatible helper for direct consumers/tests that need the default catalogue. */
    public List<Map<String,Object>> providers(String status) {
        return providerCatalogue(status, "DEFAULT", 0, 20, null);
    }

    private List<Map<String,Object>> providerCatalogue(String status, String requestedSort, int page, int size, CurrentPrincipal principal) {
        String s = status == null || status.isBlank() ? "APPROVED" : status.trim().toUpperCase(Locale.ROOT);
        if (!"APPROVED".equals(s)) throw new ApiException(400, "Only APPROVED providers are public");
        String sort = requestedSort == null ? "DEFAULT" : requestedSort.trim().toUpperCase(Locale.ROOT);
        if (!Set.of("DEFAULT", "RATING", "NEWEST", "NEAREST").contains(sort)) throw new ApiException(400, "sort must be DEFAULT, RATING, NEWEST or NEAREST");
        int safePage = Math.max(page, 0), safeSize = Math.min(Math.max(size, 1), 100);
        List<Object> args = new ArrayList<>();
        String distance = "NULL AS distance_km";
        String nearestWhere = "";
        String order;
        if ("NEAREST".equals(sort)) {
            if (principal == null || !"CUSTOMER".equals(principal.role())) throw new ApiException(401, "Customer location is required for NEAREST sort");
            Map<String,Object> location = one("SELECT latitude,longitude,geocode_status FROM user_profiles WHERE id=?", principal.profileId());
            if (location == null || location.get("latitude") == null || location.get("longitude") == null || !"RESOLVED".equals(String.valueOf(location.get("geocode_status")))) {
                throw new ApiException(409, "Customer address must be geocoded before using NEAREST sort");
            }
            distance = "ROUND(6371 * ACOS(LEAST(1, GREATEST(-1, COS(RADIANS(?)) * COS(RADIANS(p.latitude)) * COS(RADIANS(p.longitude) - RADIANS(?)) + SIN(RADIANS(?)) * SIN(RADIANS(p.latitude))))), 2) AS distance_km";
            args.add(location.get("latitude")); args.add(location.get("longitude")); args.add(location.get("latitude"));
            nearestWhere = " AND p.latitude IS NOT NULL AND p.longitude IS NOT NULL AND p.geocode_status='RESOLVED'";
            order = "distance_km ASC, p.created_at DESC";
        } else if ("RATING".equals(sort)) order = "average_rating DESC, review_count DESC, p.created_at DESC";
        else order = "p.created_at DESC, p.id DESC";
        args.add(s); args.add(safeSize); args.add((long) safePage * safeSize);
        return db.queryForList("""
                SELECT p.id, p.name, p.provider_type, p.phone, p.email, p.address,
                       p.service_area, p.description, p.cover_image_url,
                       COALESCE(review_metrics.average_rating, 0) AS average_rating,
                       COALESCE(review_metrics.review_count, 0) AS review_count,
                       DATE_FORMAT(p.created_at, '%%Y-%%m-%%dT%%H:%%i:%%s') AS created_at,
                       %s
                FROM providers p
                LEFT JOIN (
                    SELECT r.provider_id,
                           ROUND(AVG(r.rating), 2) AS average_rating,
                           COUNT(*) AS review_count
                    FROM reviews r
                    WHERE r.is_visible = 1
                    GROUP BY r.provider_id
                ) review_metrics ON review_metrics.provider_id = p.id
                WHERE p.status = ? AND p.is_active = 1%s
                ORDER BY %s
                LIMIT ? OFFSET ?
                """.formatted(distance, nearestWhere, order), args.toArray());
    }
    @GetMapping("/categories")
    public List<Map<String,Object>> categories() {
        return db.queryForList("SELECT id,name,description FROM service_categories WHERE is_active=1 ORDER BY name");
    }
    @GetMapping("/services")
    public List<Map<String,Object>> services(@RequestParam(required=false) Long providerId) {
        if (providerId == null) return db.queryForList("SELECT s.*,p.name provider_name,c.name category_name FROM services s JOIN providers p ON p.id=s.provider_id JOIN service_categories c ON c.id=s.category_id WHERE s.is_active=1 AND p.status='APPROVED' AND p.is_active=1 ORDER BY s.id DESC");
        return db.queryForList("SELECT s.*,c.name category_name FROM services s JOIN providers p ON p.id=s.provider_id JOIN service_categories c ON c.id=s.category_id WHERE s.provider_id=? AND s.is_active=1 AND p.status='APPROVED' AND p.is_active=1 ORDER BY s.id DESC", providerId);
    }

    // Pets: Customer owns their own records ---------------------------------
    @GetMapping("/pets")
    public List<Map<String,Object>> pets(@CurrentUser CurrentPrincipal p) {
        customer(p); return db.queryForList("SELECT * FROM pets WHERE customer_profile_id=? AND is_active=1 ORDER BY id DESC",p.profileId());
    }
    @PostMapping("/pets")
    public Map<String,Object> createPet(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        customer(p); required(b,"name"); required(b,"species");
        db.update("INSERT INTO pets(customer_profile_id,name,species,breed,gender,birth_date,weight_kg,color,medical_notes,is_active) VALUES(?,?,?,?,?,?,?,?,?,1)",
            p.profileId(),required(b,"name"),required(b,"species"),text(b,"breed"),or(text(b,"gender"),"UNKNOWN"),text(b,"birthDate"),decimal(b,"weightKg"),text(b,"color"),text(b,"medicalNotes"));
        return Map.of("success",true,"id",lastId());
    }
    @PutMapping("/pets/{id}")
    public Map<String,Object> updatePet(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Map<String,Object>b) {
        customer(p); own("SELECT id FROM pets WHERE id=? AND customer_profile_id=?",id,p.profileId());
        db.update("UPDATE pets SET name=COALESCE(?,name),breed=COALESCE(?,breed),gender=COALESCE(?,gender),birth_date=COALESCE(?,birth_date),weight_kg=COALESCE(?,weight_kg),color=COALESCE(?,color),medical_notes=COALESCE(?,medical_notes) WHERE id=?",
            text(b,"name"),text(b,"breed"),text(b,"gender"),text(b,"birthDate"),decimal(b,"weightKg"),text(b,"color"),text(b,"medicalNotes"),id);
        return Map.of("success",true,"id",id);
    }
    @DeleteMapping("/pets/{id}")
    public Map<String,Object> deletePet(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        customer(p); own("SELECT id FROM pets WHERE id=? AND customer_profile_id=?",id,p.profileId());
        db.update("UPDATE pets SET is_active=0 WHERE id=?",id); return Map.of("success",true,"id",id);
    }

    // Provider profile, services, staff and availability --------------------
    @GetMapping("/provider/me")
    public Map<String,Object> providerMe(@CurrentUser CurrentPrincipal p) { return providerFor(p); }
    @PutMapping("/provider/me")
    public Map<String,Object> updateProvider(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        Map<String,Object> provider=providerFor(p);
        String address = address(b);
        db.update("UPDATE providers SET name=COALESCE(?,name),phone=COALESCE(?,phone),email=COALESCE(?,email),address=COALESCE(?,address),address_line1=COALESCE(?,address_line1),ward=COALESCE(?,ward),district=COALESCE(?,district),province=COALESCE(?,province),service_area=COALESCE(?,service_area),description=COALESCE(?,description),business_hours=COALESCE(?,business_hours) WHERE id=?",
            text(b,"name"),text(b,"phone"),text(b,"email"),address,text(b,"addressLine1"),text(b,"ward"),text(b,"district"),text(b,"province"),text(b,"serviceArea"),text(b,"description"),text(b,"businessHours"),provider.get("id"));
        if (address != null && !address.equals(provider.get("address"))) locations.queueProvider(((Number) provider.get("id")).longValue());
        return Map.of("success",true,"id",provider.get("id"));
    }
    @PostMapping(value="/provider/me/cover", consumes="multipart/form-data")
    public Map<String,Object> uploadProviderCover(@CurrentUser CurrentPrincipal p, @RequestPart("file") MultipartFile file) {
        return covers.replace(providerId(p), file);
    }
    @DeleteMapping("/provider/me/cover")
    public Map<String,Object> deleteProviderCover(@CurrentUser CurrentPrincipal p) { return covers.remove(providerId(p)); }
    @GetMapping("/provider/services")
    public List<Map<String,Object>> providerServices(@CurrentUser CurrentPrincipal p) {
        return db.queryForList("SELECT * FROM services WHERE provider_id=? ORDER BY id DESC",providerId(p));
    }
    @PostMapping("/provider/services")
    public Map<String,Object> createService(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        long pid=providerId(p); long category=number(b,"categoryId"); required(b,"name");
        BigDecimal price=decimalRequired(b,"price"); int duration=(int)number(b,"durationMinutes");
        if(price.signum()<0||duration<1) throw new ApiException(400,"price and durationMinutes must be positive");
        db.update("INSERT INTO services(provider_id,category_id,name,description,price,duration_minutes,pet_type_supported,is_active) VALUES(?,?,?,?,?,?,?,1)",
          pid,category,required(b,"name"),text(b,"description"),price,duration,text(b,"petTypeSupported"));
        return Map.of("success",true,"id",lastId());
    }
    @PutMapping("/provider/services/{id}")
    public Map<String,Object> updateService(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Map<String,Object>b) {
        long pid=providerId(p); own("SELECT id FROM services WHERE id=? AND provider_id=?",id,pid);
        db.update("UPDATE services SET name=COALESCE(?,name),description=COALESCE(?,description),price=COALESCE(?,price),duration_minutes=COALESCE(?,duration_minutes),pet_type_supported=COALESCE(?,pet_type_supported),is_active=COALESCE(?,is_active) WHERE id=?",
          text(b,"name"),text(b,"description"),decimal(b,"price"),integer(b,"durationMinutes"),text(b,"petTypeSupported"),bool(b,"isActive"),id);
        return Map.of("success",true,"id",id);
    }
    @DeleteMapping("/provider/services/{id}")
    public Map<String,Object> deactivateService(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        own("SELECT id FROM services WHERE id=? AND provider_id=?",id,providerId(p));db.update("UPDATE services SET is_active=0 WHERE id=?",id);return Map.of("success",true,"id",id);
    }
    @GetMapping("/provider/staff")
    public List<Map<String,Object>> staff(@CurrentUser CurrentPrincipal p) { return db.queryForList("SELECT * FROM staff WHERE provider_id=? ORDER BY id DESC",providerId(p)); }
    @PostMapping("/provider/staff")
    public Map<String,Object> createStaff(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        required(b,"fullName"); db.update("INSERT INTO staff(provider_id,full_name,phone,email,skills,is_active) VALUES(?,?,?,?,?,1)",providerId(p),required(b,"fullName"),text(b,"phone"),text(b,"email"),text(b,"skills"));return Map.of("success",true,"id",lastId());
    }
    @PutMapping("/provider/staff/{id}")
    public Map<String,Object> updateStaff(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Map<String,Object>b) {
        own("SELECT id FROM staff WHERE id=? AND provider_id=?",id,providerId(p));db.update("UPDATE staff SET full_name=COALESCE(?,full_name),phone=COALESCE(?,phone),email=COALESCE(?,email),skills=COALESCE(?,skills),is_active=COALESCE(?,is_active) WHERE id=?",text(b,"fullName"),text(b,"phone"),text(b,"email"),text(b,"skills"),bool(b,"isActive"),id);return Map.of("success",true,"id",id);
    }
    @DeleteMapping("/provider/staff/{id}")
    public Map<String,Object> deactivateStaff(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        own("SELECT id FROM staff WHERE id=? AND provider_id=?",id,providerId(p));db.update("UPDATE staff SET is_active=0 WHERE id=?",id);return Map.of("success",true,"id",id);
    }
    @GetMapping("/provider/schedules")
    public List<Map<String,Object>> schedules(@CurrentUser CurrentPrincipal p) {
        return db.queryForList("SELECT ss.* FROM staff_schedules ss JOIN staff s ON s.id=ss.staff_id WHERE s.provider_id=? ORDER BY ss.start_at",providerId(p));
    }
    @PostMapping("/provider/schedules")
    public Map<String,Object> createSchedule(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        long sid=number(b,"staffId"); own("SELECT id FROM staff WHERE id=? AND provider_id=?",sid,providerId(p));required(b,"startAt");required(b,"endAt");
        db.update("INSERT INTO staff_schedules(staff_id,start_at,end_at,status,note) VALUES(?,?,?,?,?)",sid,required(b,"startAt"),required(b,"endAt"),or(text(b,"status"),"AVAILABLE"),text(b,"note"));return Map.of("success",true,"id",lastId());
    }

    @PutMapping("/provider/schedules/{id}")
    public Map<String,Object> updateSchedule(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Map<String,Object>b) {
        own("SELECT ss.id FROM staff_schedules ss JOIN staff s ON s.id=ss.staff_id WHERE ss.id=? AND s.provider_id=?",id,providerId(p));
        db.update("UPDATE staff_schedules SET start_at=COALESCE(?,start_at),end_at=COALESCE(?,end_at),status=COALESCE(?,status),note=COALESCE(?,note) WHERE id=?",text(b,"startAt"),text(b,"endAt"),text(b,"status"),text(b,"note"),id);return Map.of("success",true,"id",id);
    }
    @DeleteMapping("/provider/schedules/{id}")
    public Map<String,Object> deleteSchedule(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        own("SELECT ss.id FROM staff_schedules ss JOIN staff s ON s.id=ss.staff_id WHERE ss.id=? AND s.provider_id=?",id,providerId(p));db.update("DELETE FROM staff_schedules WHERE id=?",id);return Map.of("success",true,"id",id);
    }

    // Provider reporting and relationship views -----------------------------
    @GetMapping("/provider/customers") public List<Map<String,Object>> providerCustomers(@CurrentUser CurrentPrincipal p) { return db.queryForList("SELECT u.id,u.full_name,u.email,u.phone,COUNT(b.id) booking_count,MAX(b.booking_start) last_booking_at FROM bookings b JOIN user_profiles u ON u.id=b.customer_profile_id WHERE b.provider_id=? GROUP BY u.id,u.full_name,u.email,u.phone ORDER BY last_booking_at DESC", providerId(p)); }
    @GetMapping("/provider/pets") public List<Map<String,Object>> providerPets(@CurrentUser CurrentPrincipal p) { return db.queryForList("SELECT pt.id,pt.name,pt.species,pt.breed,pt.gender,pt.birth_date,pt.weight_kg,u.full_name customer_name,COUNT(b.id) booking_count,MAX(b.booking_start) last_booking_at FROM bookings b JOIN pets pt ON pt.id=b.pet_id JOIN user_profiles u ON u.id=pt.customer_profile_id WHERE b.provider_id=? GROUP BY pt.id,pt.name,pt.species,pt.breed,pt.gender,pt.birth_date,pt.weight_kg,u.full_name ORDER BY last_booking_at DESC", providerId(p)); }
    @GetMapping("/provider/reviews") public List<Map<String,Object>> providerReviews(@CurrentUser CurrentPrincipal p) { return db.queryForList("SELECT r.*,u.full_name customer_name,s.name service_name FROM reviews r JOIN user_profiles u ON u.id=r.customer_profile_id JOIN bookings b ON b.id=r.booking_id JOIN services s ON s.id=b.service_id WHERE r.provider_id=? ORDER BY r.created_at DESC", providerId(p)); }
    @PostMapping("/provider/reviews/{reviewId}/reply")
    @Transactional
    public Map<String,Object> replyToReview(@CurrentUser CurrentPrincipal p, @PathVariable long reviewId,
                                             @Valid @RequestBody ReviewReplyRequest request) {
        long providerId = providerId(p);
        Map<String,Object> review = one("SELECT id,customer_profile_id FROM reviews WHERE id=? AND provider_id=?", reviewId, providerId);
        if (review == null) throw new ApiException(404, "Review not found for this provider");
        db.update("UPDATE reviews SET provider_reply=?,provider_replied_at=CURRENT_TIMESTAMP,provider_replied_by_profile_id=? WHERE id=?",
                request.content().trim(), p.profileId(), reviewId);
        return one("SELECT id,provider_reply,provider_replied_at,provider_replied_by_profile_id FROM reviews WHERE id=?", reviewId);
    }
    @GetMapping("/provider/dashboard") public Map<String,Object> providerDashboard(@CurrentUser CurrentPrincipal p) { long id=providerId(p); Map<String,Object> c=one("SELECT COUNT(*) total_bookings,SUM(status IN ('PENDING','PENDING_APPROVAL')) pending_bookings,SUM(status='COMPLETED') completed_bookings,COALESCE(SUM(CASE WHEN status='COMPLETED' THEN estimated_price ELSE 0 END),0) completed_revenue FROM bookings WHERE provider_id=? AND status<>'PENDING_PAYMENT'",id); Map<String,Object> r=one("SELECT COUNT(*) review_count,COALESCE(AVG(rating),0) average_rating FROM reviews WHERE provider_id=? AND is_visible=1",id); Map<String,Object> x=new LinkedHashMap<>();x.putAll(c);x.putAll(r);return x; }
    @GetMapping("/provider/revenue") public List<Map<String,Object>> providerRevenue(@CurrentUser CurrentPrincipal p) { return db.queryForList("SELECT DATE(booking_end) booking_date,COUNT(*) completed_bookings,COALESCE(SUM(estimated_price),0) revenue FROM bookings WHERE provider_id=? AND status='COMPLETED' GROUP BY DATE(booking_end) ORDER BY booking_date DESC LIMIT 30",providerId(p)); }

    // Booking lifecycle ------------------------------------------------------
    @GetMapping("/bookings")
    public List<Map<String,Object>> bookings(@CurrentUser CurrentPrincipal p) {
        if("CUSTOMER".equals(p.role())) return db.queryForList("SELECT b.*,pr.name provider_name,s.name service_name FROM bookings b JOIN providers pr ON pr.id=b.provider_id JOIN services s ON s.id=b.service_id WHERE b.customer_profile_id=? ORDER BY b.booking_start DESC",p.profileId());
        if("PROVIDER".equals(p.role())) { providerId(p); return db.queryForList("SELECT b.*,u.full_name customer_name,s.name service_name FROM bookings b JOIN providers pr ON pr.id=b.provider_id JOIN user_profiles u ON u.id=b.customer_profile_id JOIN services s ON s.id=b.service_id WHERE pr.owner_profile_id=? AND b.status<>'PENDING_PAYMENT' ORDER BY b.booking_start DESC",p.profileId()); }
        throw new ApiException(403,"Unsupported role");
    }
    @PostMapping("/bookings")
    @Transactional
    public Map<String,Object> createBooking(@CurrentUser CurrentPrincipal p,
                                             @Valid @RequestBody CreateBookingRequest request) {
        customer(p);
        long pet=request.petId(),provider=request.providerId(),service=request.serviceId();
        own("SELECT id FROM pets WHERE id=? AND customer_profile_id=? AND is_active=1",pet,p.profileId());
        Map<String,Object>s=one("SELECT s.* FROM services s JOIN providers pr ON pr.id=s.provider_id WHERE s.id=? AND s.provider_id=? AND s.is_active=1 AND pr.status='APPROVED' AND pr.is_active=1",service,provider);if(s==null)throw new ApiException(400,"Service is unavailable");
        String start = parseBookingStart(request.bookingStart());
        Long staff=request.staffId();
        if(staff!=null) {
            own("SELECT st.id FROM staff st WHERE st.id=? AND st.provider_id=? AND st.is_active=1",staff,provider);
            Integer conflict=db.queryForObject("SELECT COUNT(*) FROM bookings WHERE staff_id=? AND status IN ('PENDING','CONFIRMED','CHECKED_IN','IN_SERVICE') AND booking_start < DATE_ADD(?,INTERVAL ? MINUTE) AND booking_end > ?",Integer.class,staff,start,s.get("duration_minutes"),start);
            if(conflict != null && conflict > 0) throw new ApiException(409,"Selected staff already has an overlapping booking");
        }
        db.update("INSERT INTO bookings(customer_profile_id,pet_id,provider_id,service_id,staff_id,booking_start,booking_end,status,estimated_price,customer_note) VALUES(?,?,?,?,?,?,DATE_ADD(?,INTERVAL ? MINUTE),'PENDING_PAYMENT',?,?)",p.profileId(),pet,provider,service,staff,start,start,s.get("duration_minutes"),s.get("price"),request.customerNote());
        long bookingId=lastId();
        Map<String,Object> payment=wallets.fundBooking(p.profileId(),bookingId,(BigDecimal)s.get("price"),PaymentMethod.from(request.paymentMethod()));
        Map<String,Object> result=new LinkedHashMap<>(); result.put("success",true);result.put("id",bookingId);result.put("payment",payment);return result;
    }
    @PutMapping("/bookings/{id}/status")
    @Transactional
    public Map<String,Object> bookingStatus(@CurrentUser CurrentPrincipal p,@PathVariable long id,@Valid @RequestBody BookingStatusRequest request) {
        Map<String,Object> booking=one("SELECT * FROM bookings WHERE id=?",id);if(booking==null)throw new ApiException(404,"Booking not found");
        String next=request.status().trim().toUpperCase(Locale.ROOT); String current=String.valueOf(booking.get("status"));
        boolean customer="CUSTOMER".equals(p.role())&&((Number)booking.get("customer_profile_id")).longValue()==p.profileId()&&"CANCELLED".equals(next);
        boolean provider="PROVIDER".equals(p.role())&&ownsProvider(((Number)booking.get("provider_id")).longValue(),p)&&List.of("CONFIRMED","REJECTED","CHECKED_IN","IN_SERVICE","SERVICE_DONE").contains(next);
        // A provider may report that work is done, but never settles escrow.
        // The dedicated customer confirmation endpoint is the only normal path
        // that can move SERVICE_DONE to COMPLETED.
        if (provider && "SERVICE_DONE".equals(next)) {
            return workflow.providerMarksServiceDone(p, id, request.providerNote(), request.note());
        }
        if(!(customer||provider)||!transition(current,next))throw new ApiException(403,"Booking status change is not allowed");
        db.update("UPDATE bookings SET status=?,cancel_reason=CASE WHEN ?='CANCELLED' THEN ? ELSE cancel_reason END,provider_note=COALESCE(?,provider_note) WHERE id=?",next,next,request.cancelReason(),request.providerNote(),id);
        db.update("INSERT INTO booking_status_history(booking_id,previous_status,new_status,changed_by_profile_id,note) VALUES(?,?,?,?,?)",id,current,next,p.profileId(),request.note());
        // A cancelled, unpaid booking must not remain an open payment target.
        // This also makes a delayed bank webhook harmless and auditable: the
        // webhook will see a cancelled deposit/booking and cannot create escrow.
        if ("CANCELLED".equals(next) && "PENDING_PAYMENT".equals(current)) {
            db.update("UPDATE payment_deposits SET status='CANCELLED' WHERE booking_id=? AND status='CREATED'", id);
        }
        if (!customer) {
            db.update("INSERT INTO notifications(recipient_profile_id,title,content,notification_type,reference_type,reference_id) VALUES(?,?,?,?,?,?)",
                booking.get("customer_profile_id"),
                "Cập nhật lịch hẹn",
                "Booking #" + id + " đã được cập nhật: " + next,
                "BOOKING_STATUS", "BOOKING", id);
        }
        if ("REJECTED".equals(next) || "CANCELLED".equals(next)) wallets.releaseEscrowForBooking(id, "REJECTED".equals(next) ? "provider rejected booking" : "customer cancelled booking");
        if ("CONFIRMED".equals(next)) workflowOutbox.enqueue(id, BookingWorkflowEvent.PROVIDER_APPROVED, Map.of("providerProfileId", p.profileId()));
        if ("REJECTED".equals(next)) workflowOutbox.enqueue(id, BookingWorkflowEvent.PROVIDER_REJECTED, Map.of("providerProfileId", p.profileId()));
        if ("CANCELLED".equals(next)) workflowOutbox.enqueue(id, BookingWorkflowEvent.CANCELLED, Map.of("customerProfileId", p.profileId()));
        return Map.of("success",true,"id",id,"status",next);
    }

    /** Customer confirmation is deliberately separate from generic status updates. */
    @PostMapping("/bookings/{id}/confirm-completion")
    public Map<String,Object> confirmCompletion(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody(required=false) Map<String,Object> b) {
        return workflow.customerConfirmsCompletion(p, id, b == null ? null : text(b,"note"));
    }

    /** Customer can stop payout and create the dispute in one ACID transaction. */
    @PostMapping("/bookings/{id}/disputes")
    public Map<String,Object> openDispute(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody DisputeRequest request) {
        return workflow.customerOpensDispute(p, id, request == null ? null : request.content());
    }

    @PutMapping("/bookings/{id}/reschedule")
    public Map<String,Object> reschedule(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Map<String,Object>b) {
        customer(p); Map<String,Object> booking=one("SELECT * FROM bookings WHERE id=? AND customer_profile_id=?",id,p.profileId());
        if(booking==null) throw new ApiException(404,"Booking not found");
        if(!List.of("PENDING","CONFIRMED").contains(String.valueOf(booking.get("status")))) throw new ApiException(409,"This booking can no longer be rescheduled");
        String start=required(b,"bookingStart"); Map<String,Object> service=one("SELECT duration_minutes FROM services WHERE id=?",booking.get("service_id"));
        if(service==null) throw new ApiException(409,"Service unavailable");
        Object staff=booking.get("staff_id");
        if(staff!=null) { Integer conflicts=db.queryForObject("SELECT COUNT(*) FROM bookings WHERE staff_id=? AND id<>? AND status IN ('PENDING','CONFIRMED','CHECKED_IN','IN_SERVICE') AND booking_start<DATE_ADD(?,INTERVAL ? MINUTE) AND booking_end>?",Integer.class,staff,id,start,service.get("duration_minutes"),start); if(conflicts!=null&&conflicts>0) throw new ApiException(409,"Selected staff already has an overlapping booking"); }
        db.update("UPDATE bookings SET booking_start=?,booking_end=DATE_ADD(?,INTERVAL ? MINUTE),status='PENDING' WHERE id=?",start,start,service.get("duration_minutes"),id);
        db.update("INSERT INTO booking_status_history(booking_id,previous_status,new_status,changed_by_profile_id,note) VALUES(?,?,?,?,?)",id,booking.get("status"),"PENDING",p.profileId(),"Customer requested reschedule");
        return Map.of("success",true,"id",id,"status","PENDING");
    }

    // Reviews and notifications ---------------------------------------------
    @GetMapping("/reviews")
    public List<Map<String,Object>> reviews(@RequestParam(required=false) Long providerId) {
        return providerId==null
                ? db.queryForList("SELECT r.* FROM reviews r JOIN providers p ON p.id=r.provider_id WHERE r.is_visible=1 AND p.status='APPROVED' AND p.is_active=1 ORDER BY r.id DESC")
                : db.queryForList("SELECT r.* FROM reviews r JOIN providers p ON p.id=r.provider_id WHERE r.provider_id=? AND r.is_visible=1 AND p.status='APPROVED' AND p.is_active=1 ORDER BY r.id DESC",providerId);
    }
    @PostMapping("/reviews")
    public Map<String,Object> createReview(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        customer(p);long bookingId=number(b,"bookingId");Map<String,Object>x=one("SELECT * FROM bookings WHERE id=? AND customer_profile_id=? AND status='COMPLETED'",bookingId,p.profileId());if(x==null)throw new ApiException(403,"Only completed own bookings can be reviewed");
        int rating=(int)number(b,"rating");if(rating<1||rating>5)throw new ApiException(400,"rating must be 1 to 5");
        db.update("INSERT INTO reviews(booking_id,customer_profile_id,provider_id,rating,comment) VALUES(?,?,?,?,?)",bookingId,p.profileId(),x.get("provider_id"),rating,text(b,"comment"));return Map.of("success",true,"id",lastId());
    }
    @PutMapping("/reviews/{id}")
    public Map<String,Object> updateReview(@CurrentUser CurrentPrincipal p,@PathVariable long id,@RequestBody Map<String,Object>b) {
        customer(p); own("SELECT id FROM reviews WHERE id=? AND customer_profile_id=?",id,p.profileId());
        Integer rating=integer(b,"rating");if(rating!=null&&(rating<1||rating>5))throw new ApiException(400,"rating must be 1 to 5");
        db.update("UPDATE reviews SET rating=COALESCE(?,rating),comment=COALESCE(?,comment) WHERE id=?",rating,text(b,"comment"),id);return Map.of("success",true,"id",id);
    }
    @DeleteMapping("/reviews/{id}")
    public Map<String,Object> deleteReview(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        customer(p);own("SELECT id FROM reviews WHERE id=? AND customer_profile_id=?",id,p.profileId());db.update("DELETE FROM reviews WHERE id=?",id);return Map.of("success",true,"id",id);
    }
    @GetMapping("/notifications")
    public List<Map<String,Object>> notifications(@CurrentUser CurrentPrincipal p,
                                                  @RequestParam(required=false) Integer page,
                                                  @RequestParam(required=false) Integer size,
                                                  HttpServletResponse response) {
        long unread = countUnreadNotifications(p.profileId());
        if (response != null) {
            response.setHeader("X-Unread-Count", String.valueOf(unread));
        }
        if (size == null) {
            return db.queryForList("SELECT * FROM notifications WHERE recipient_profile_id=? ORDER BY created_at DESC, id DESC", p.profileId());
        }
        int safePage = page == null ? 0 : Math.max(page, 0);
        int safeSize = Math.min(Math.max(size, 1), 100);
        if (response != null) {
            response.setHeader("X-Page", String.valueOf(safePage));
            response.setHeader("X-Page-Size", String.valueOf(safeSize));
        }
        return db.queryForList("SELECT * FROM notifications WHERE recipient_profile_id=? ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
                p.profileId(), safeSize, (long) safePage * safeSize);
    }
    public List<Map<String,Object>> notifications(CurrentPrincipal p) {
        return notifications(p, null, null, null);
    }
    @GetMapping("/notifications/unread-count")
    public Map<String,Object> unreadNotifications(@CurrentUser CurrentPrincipal p) {
        return Map.of("unreadCount", countUnreadNotifications(p.profileId()));
    }
    @PutMapping("/notifications/{id}/read")
    @Transactional
    public Map<String,Object> read(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        int updated = db.update("UPDATE notifications SET is_read=1,read_at=COALESCE(read_at,CURRENT_TIMESTAMP) WHERE id=? AND recipient_profile_id=? AND is_read=0", id, p.profileId());
        return Map.of("success", true, "id", id, "updated", updated, "unreadCount", countUnreadNotifications(p.profileId()));
    }
    @PutMapping("/notifications/read-all")
    @Transactional
    public Map<String,Object> readAll(@CurrentUser CurrentPrincipal p) {
        int updated = db.update("UPDATE notifications SET is_read=1,read_at=CURRENT_TIMESTAMP WHERE recipient_profile_id=? AND is_read=0", p.profileId());
        return Map.of("success", true, "updated", updated, "unreadCount", countUnreadNotifications(p.profileId()));
    }
    private long countUnreadNotifications(long profileId) {
        Long count = db.queryForObject("SELECT COUNT(*) FROM notifications WHERE recipient_profile_id=? AND is_read=0", Long.class, profileId);
        return count == null ? 0L : count;
    }

    // Customer care notes ---------------------------------------------------
    @GetMapping("/care-notes")
    public List<Map<String,Object>> careNotes(@CurrentUser CurrentPrincipal p) {
        customer(p);
        return db.queryForList("SELECT n.*,pt.name pet_name FROM care_notes n LEFT JOIN pets pt ON pt.id=n.pet_id WHERE n.customer_profile_id=? ORDER BY n.created_at DESC,n.id DESC",p.profileId());
    }
    @PostMapping("/care-notes")
    public Map<String,Object> createCareNote(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        customer(p);
        String title=required(b,"title"); String content=text(b,"content");
        if(title.length()>180) throw new ApiException(400,"title must be at most 180 characters");
        if(content!=null&&content.length()>5000) throw new ApiException(400,"content must be at most 5000 characters");
        Long petId=b.get("petId")==null?null:number(b,"petId");
        if(petId!=null) own("SELECT id FROM pets WHERE id=? AND customer_profile_id=? AND is_active=1",petId,p.profileId());
        db.update("INSERT INTO care_notes(customer_profile_id,pet_id,title,content) VALUES(?,?,?,?)",p.profileId(),petId,title,content);
        return Map.of("success",true,"id",lastId());
    }
    @DeleteMapping("/care-notes/{id}")
    public Map<String,Object> deleteCareNote(@CurrentUser CurrentPrincipal p,@PathVariable long id) {
        customer(p); own("SELECT id FROM care_notes WHERE id=? AND customer_profile_id=?",id,p.profileId());
        db.update("DELETE FROM care_notes WHERE id=?",id); return Map.of("success",true,"id",id);
    }

    @GetMapping("/complaints")
    public List<Map<String,Object>> complaints(@CurrentUser CurrentPrincipal p) { customer(p); return db.queryForList("SELECT * FROM complaints WHERE customer_profile_id=? ORDER BY created_at DESC",p.profileId()); }
    @PostMapping("/complaints")
    public Map<String,Object> complaint(@CurrentUser CurrentPrincipal p,@RequestBody Map<String,Object>b) {
        customer(p); long bookingId=number(b,"bookingId"); required(b,"content"); Map<String,Object> booking=one("SELECT * FROM bookings WHERE id=? AND customer_profile_id=?",bookingId,p.profileId());
        if(booking==null) throw new ApiException(404,"Booking not found");
        db.update("INSERT INTO complaints(booking_id,customer_profile_id,provider_id,content,status) VALUES(?,?,?,?, 'OPEN')",bookingId,p.profileId(),booking.get("provider_id"),required(b,"content"));
        return Map.of("success",true,"id",lastId());
    }

    private Map<String,Object> providerFor(CurrentPrincipal p){return providerAccess.requireProviderProfile(p);}
    private long providerId(CurrentPrincipal p){return ((Number)providerAccess.requireApprovedProvider(p).get("id")).longValue();}
    private boolean ownsProvider(long id,CurrentPrincipal principal){
        Map<String,Object> provider = providerAccess.requireApprovedProvider(principal);
        return ((Number) provider.get("id")).longValue() == id;
    }
    private void customer(CurrentPrincipal p){if(!"CUSTOMER".equals(p.role()))throw new ApiException(403,"Customer account required");}
    private void own(String q,Object...args){if(one(q,args)==null)throw new ApiException(403,"Record not found or not owned by you");}
    private Map<String,Object> one(String q,Object...args){List<Map<String,Object>>r=db.queryForList(q,args);return r.isEmpty()?null:r.get(0);}
    private long lastId(){return db.queryForObject("SELECT LAST_INSERT_ID()",Long.class);}
    private String text(Map<String,Object>b,String k){Object v=b.get(k);return v==null?null:v.toString().trim();}
    private String address(Map<String,Object> body) {
        String joined = java.util.stream.Stream.of(text(body,"addressLine1"),text(body,"ward"),text(body,"district"),text(body,"province"))
                .filter(Objects::nonNull).filter(value -> !value.isBlank()).collect(java.util.stream.Collectors.joining(", "));
        return joined.isBlank() ? text(body,"address") : joined;
    }
    private String required(Map<String,Object>b,String k){String v=text(b,k);if(v==null||v.isBlank())throw new ApiException(400,k+" is required");return v;}
    private long number(Map<String,Object>b,String k){try{return Long.parseLong(String.valueOf(b.get(k)));}catch(Exception e){throw new ApiException(400,k+" is required");}}
    private Integer integer(Map<String,Object>b,String k){try{return b.get(k)==null?null:Integer.valueOf(String.valueOf(b.get(k)));}catch(Exception e){throw new ApiException(400,k+" must be an integer");}}
    private BigDecimal decimal(Map<String,Object>b,String k){try{return b.get(k)==null?null:new BigDecimal(String.valueOf(b.get(k)));}catch(Exception e){throw new ApiException(400,k+" must be a number");}}
    private BigDecimal decimalRequired(Map<String,Object>b,String k){BigDecimal x=decimal(b,k);if(x==null)throw new ApiException(400,k+" is required");return x;}
    private Boolean bool(Map<String,Object>b,String k){return b.get(k)==null?null:Boolean.valueOf(String.valueOf(b.get(k)));}
    private String or(String a,String b){return a==null||a.isBlank()?b:a;}
    private String parseBookingStart(String value) {
        try {
            return LocalDateTime.parse(value.trim()).toString();
        } catch (DateTimeParseException e) {
            throw new ApiException(400, "bookingStart must use ISO local date-time, e.g. 2026-10-13T14:30:00");
        }
    }
    private boolean transition(String from,String to){return Map.of(
        "PENDING_PAYMENT",List.of("CANCELLED"),
        "PENDING_APPROVAL",List.of("CONFIRMED","REJECTED","CANCELLED"),
        "PENDING",List.of("CONFIRMED","REJECTED","CANCELLED"),
        "CONFIRMED",List.of("CHECKED_IN","CANCELLED"),
        "CHECKED_IN",List.of("IN_SERVICE","CANCELLED"),
        "IN_SERVICE",List.of("SERVICE_DONE")
    ).getOrDefault(from,List.of()).contains(to);}
}
