package com.pawcare.publicapi.ai;

import com.fasterxml.jackson.databind.ObjectMapper;
import java.math.BigDecimal;
import java.util.*;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

/** Writes a deliberately small, non-PII event in the business transaction. */
@Service
public class AiOutboxService {
    private final JdbcTemplate db; private final ObjectMapper json; private final boolean enabled;
    public AiOutboxService(JdbcTemplate db, ObjectMapper json, @Value("${pawcare.ai.enabled:false}") boolean enabled) { this.db=db; this.json=json; this.enabled=enabled; }
    public void enqueue(String type, long id, String event, Map<String,Object> ignoredCallerFeatures) {
        if (!enabled) return;
        try {
            // Only paid deposits currently have a complete, real, non-sensitive feature set.
            // Other callers remain harmless no-ops until their aggregates can supply the same contract.
            if (!"PAYMENT_DEPOSIT".equals(type) || !"PAYMENT_DEPOSIT_PAID".equals(event)) return;
            Map<String,Object> features = paymentDepositFeatures(id);
            if (features == null) return;
            String key=type+":"+id+":"+event+":v2";
            db.update("INSERT IGNORE INTO ai_scoring_outbox(aggregate_type,aggregate_id,event_type,payload_version,feature_snapshot,dedupe_key) VALUES(?,?,?,?,CAST(? AS JSON),?)", type,id,event,2,json.writeValueAsString(features),key);
        } catch (RuntimeException ignored) { /* optional AI must not break money movement */ }
        catch (Exception ignored) { /* serialization is optional too */ }
    }

    private Map<String,Object> paymentDepositFeatures(long depositId) {
        var rows = db.queryForList("""
                SELECT p.amount amount_vnd,p.user_id,p.booking_id,p.created_at,u.created_at account_created_at,
                  b.estimated_price service_expected_price
                FROM payment_deposits p JOIN user_profiles u ON u.id=p.user_id
                LEFT JOIN bookings b ON b.id=p.booking_id WHERE p.id=? AND p.status IN ('PAID','ESCROW_HELD')
                """, depositId);
        if (rows.isEmpty()) return null;
        Map<String,Object> row=rows.get(0); BigDecimal amount=(BigDecimal)row.get("amount_vnd");
        long user=((Number)row.get("user_id")).longValue(); Date at=(Date)row.get("created_at");
        var prior=db.queryForList("SELECT amount,created_at,status FROM payment_deposits WHERE user_id=? AND id<>? AND created_at<? AND status IN ('PAID','ESCROW_HELD','FAILED') ORDER BY created_at",user,depositId,at);
        List<BigDecimal> paid=new ArrayList<>(), last30=new ArrayList<>(); int c10=0,c1h=0,c24=0,failed=0; BigDecimal sum24=BigDecimal.ZERO; Date previous=null;
        long now=at.getTime(); for(var p:prior){Date created=(Date)p.get("created_at");long age=now-created.getTime();if("FAILED".equals(p.get("status")))failed++; else { BigDecimal value=(BigDecimal)p.get("amount"); paid.add(value); if(age<=2592000000L)last30.add(value); previous=created; if(age<=600000)c10++;if(age<=3600000)c1h++;if(age<=86400000){c24++;sum24=sum24.add(value);} }}
        last30.sort(Comparator.naturalOrder()); BigDecimal median=last30.isEmpty()?BigDecimal.ZERO:last30.get((last30.size()-1)/2).add(last30.get(last30.size()/2)).divide(BigDecimal.valueOf(2));
        boolean baseline=paid.size()>=3; boolean escrow=row.get("booking_id")!=null; BigDecimal expected=(BigDecimal)row.get("service_expected_price");
        Map<String,Object> out=new LinkedHashMap<>(); out.put("amountVnd",amount);out.put("amountLog",Math.log1p(amount.doubleValue()));out.put("isBookingEscrow",escrow?1:0);out.put("accountAgeDays",Math.max(0,(at.getTime()-((Date)row.get("account_created_at")).getTime())/86400000));out.put("priorPaymentCount",paid.size());out.put("customerMedianAmount30d",median);out.put("amountToCustomerMedianRatio",baseline&&median.signum()>0?amount.divide(median,4,java.math.RoundingMode.HALF_UP):BigDecimal.ONE);out.put("hasCustomerBaseline",baseline?1:0);out.put("serviceExpectedPrice",expected==null?BigDecimal.ZERO:expected);out.put("amountToServicePriceRatio",expected==null||expected.signum()==0?BigDecimal.ONE:amount.divide(expected,4,java.math.RoundingMode.HALF_UP));out.put("transactionCount10m",c10);out.put("transactionCount1h",c1h);out.put("transactionCount24h",c24);out.put("amountSum24hBefore",sum24);out.put("minutesSincePreviousPayment",previous==null?-1:(at.getTime()-previous.getTime())/60000);out.put("priorFailedAttempts",failed);out.put("hourOfDay",at.toInstant().atZone(java.time.ZoneId.of("Asia/Ho_Chi_Minh")).getHour());out.put("dayOfWeek",at.toInstant().atZone(java.time.ZoneId.of("Asia/Ho_Chi_Minh")).getDayOfWeek().getValue());out.put("paymentContext",escrow?"BOOKING_ESCROW_PAYMENT":"WALLET_TOP_UP");
        return out;
    }
}
