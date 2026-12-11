package com.pawcare.publicapi.availability;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

@Component
public class PaymentHoldExpiry {
    private final JdbcTemplate db;
    private final TransactionTemplate transaction;
    public PaymentHoldExpiry(JdbcTemplate db,TransactionTemplate transaction) { this.db=db; this.transaction=transaction; }
    @Scheduled(fixedDelayString="${pawcare.booking.payment-hold-check-ms:30000}")
    public void expire() {
        for (Long id : db.queryForList("SELECT id FROM bookings WHERE status='PENDING_PAYMENT' AND payment_hold_expires_at IS NOT NULL AND payment_hold_expires_at<=CURRENT_TIMESTAMP LIMIT 100",Long.class)) {
            transaction.executeWithoutResult(s -> {
                int changed=db.update("UPDATE bookings SET status='EXPIRED',cancel_reason='Payment hold expired' WHERE id=? AND status='PENDING_PAYMENT' AND payment_hold_expires_at<=CURRENT_TIMESTAMP",id);
                if(changed>0) db.update("INSERT INTO booking_status_history(booking_id,previous_status,new_status,note) VALUES(?,'PENDING_PAYMENT','EXPIRED','Payment hold expired')",id);
            });
        }
    }
}
