package com.pawcare.publicapi.ai;

import static org.junit.jupiter.api.Assertions.*;
import java.util.Map;
import org.junit.jupiter.api.Test;

class AiRiskPolicyTest {
    private final AiRiskPolicy policy = new AiRiskPolicy(3, 6, 5);

    @Test void newAccountSmallEscrowDoesNotBecomeHighForMissingBaseline() {
        assertEquals("MEDIUM", policy.cap("HIGH", Map.of("hasCustomerBaseline", 0, "priorPaymentCount", 0,
                "transactionCount10m", 0, "priorFailedAttempts", 0)));
    }

    @Test void extremeVelocityMayRemainHighDespiteSparseHistory() {
        assertEquals("HIGH", policy.cap("HIGH", Map.of("hasCustomerBaseline", 0, "priorPaymentCount", 0,
                "transactionCount10m", 6, "priorFailedAttempts", 0)));
    }

    @Test void v2AllowListExcludesPiiAndKeepsPaymentContext() {
        var safe = AiRiskFeatures.allow(Map.of("amountVnd", 2000, "paymentContext", "BOOKING_ESCROW_PAYMENT",
                "email", "customer@example.invalid", "bankAccount", "123"), 2);
        assertEquals(2, safe.size());
        assertEquals("BOOKING_ESCROW_PAYMENT", safe.get("paymentContext"));
        assertFalse(safe.containsKey("email"));
    }
}
