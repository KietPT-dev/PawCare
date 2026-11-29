package com.pawcare.publicapi.ai;

import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

import com.fasterxml.jackson.databind.ObjectMapper;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import java.util.Date;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

class AiOutboxServiceTest {
    @Test void writesCompleteSanitizedPaymentFeaturesWithStableDedupeKey() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        Date eventAt = new Date();
        when(db.queryForList(startsWith("SELECT p.amount amount_vnd"), eq(9L))).thenReturn(List.of(Map.of(
                "amount_vnd", new BigDecimal("2000"), "user_id", 4L, "booking_id", 5L,
                "created_at", eventAt, "account_created_at", new Date(eventAt.getTime()-86400000L),
                "service_expected_price", new BigDecimal("2000"))));
        when(db.queryForList(startsWith("SELECT amount,created_at,status"), eq(4L), eq(9L), eq(eventAt))).thenReturn(List.of());
        AiOutboxService service = new AiOutboxService(db, new ObjectMapper(), true);
        service.enqueue("PAYMENT_DEPOSIT", 9, "PAYMENT_DEPOSIT_PAID", Map.of("email", "never-used@example.test"));
        verify(db).update(startsWith("INSERT IGNORE INTO ai_scoring_outbox"),
                eq("PAYMENT_DEPOSIT"), eq(9L), eq("PAYMENT_DEPOSIT_PAID"), eq(2),
                argThat((String snapshot) -> !snapshot.contains("email") && !snapshot.contains("bank")),
                eq("PAYMENT_DEPOSIT:9:PAYMENT_DEPOSIT_PAID:v2"));
    }

    @Test void unsupportedAggregateDoesNotEnqueueIncompleteEvent() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        new AiOutboxService(db, new ObjectMapper(), true).enqueue("BOOKING", 9, "BOOKING_FUNDED", Map.of());
        verifyNoInteractions(db);
    }
}
