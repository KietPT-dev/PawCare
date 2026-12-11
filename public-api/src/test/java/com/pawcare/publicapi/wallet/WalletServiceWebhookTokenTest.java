package com.pawcare.publicapi.wallet;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.*;

import com.pawcare.publicapi.bonita.BookingWorkflowOutbox;
import java.util.List;
import java.util.Map;
import java.math.BigDecimal;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

class WalletServiceWebhookTokenTest {
    @Test
    void expiredBookingCreditsWalletWithoutHoldingEscrow() {
        JdbcTemplate db=mock(JdbcTemplate.class);
        BookingWorkflowOutbox outbox=mock(BookingWorkflowOutbox.class);
        when(db.queryForList(anyString(),any(Object[].class))).thenAnswer(call -> {
            String sql=call.getArgument(0);
            if(sql.contains("WHERE bank_tran_id=?")) return List.of();
            if(sql.contains("WHERE payment_code=?")) return List.of(Map.of("id",8L,"booking_id",77L,"status","CREATED","amount",new BigDecimal("50000"),"user_id",11L));
            if(sql.contains("FROM bookings") && sql.contains("FOR UPDATE")) return List.of(Map.of("id",77L,"status","PENDING_PAYMENT"));
            if(sql.contains("FROM wallets")) return List.of(Map.of("id",20L,"available_balance",new BigDecimal("10000"),"locked_balance",BigDecimal.ZERO));
            return List.of();
        });
        when(db.queryForObject(contains("payment_hold_expires_at"),eq(Integer.class),anyLong())).thenReturn(1);
        WalletService service=new WalletService(db,outbox,"webhook-secret","MB","123","PawCare");
        Map<String,Object> result=service.processBankWebhook("webhook-secret",Map.of("referenceCode","late-1","content","PAW8","transferAmount",50000));
        assertEquals(true,result.get("creditedToWallet"));
        verify(db).update("UPDATE wallets SET available_balance=? WHERE id=?",new BigDecimal("60000.00"),20L);
        verify(db,never()).update(startsWith("UPDATE wallets SET available_balance=?, locked_balance"),any(Object[].class));
        verifyNoInteractions(outbox);
    }

    @Test
    void removesApiKeySchemeCaseInsensitively() {
        assertEquals("secret-value", WalletService.normalizeWebhookToken("  ApIkEy secret-value  "));
    }

    @Test
    void removesBearerSchemeCaseInsensitively() {
        assertEquals("secret-value", WalletService.normalizeWebhookToken("BEARER secret-value"));
    }

    @Test
    void keepsRawInternalTokenAndHandlesNull() {
        assertEquals("secret-value", WalletService.normalizeWebhookToken(" secret-value "));
        assertEquals("", WalletService.normalizeWebhookToken(null));
    }

    @Test
    void duplicateBankTransactionReturnsIdempotentResultWithoutMovingMoneyAgain() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        BookingWorkflowOutbox outbox = mock(BookingWorkflowOutbox.class);
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(call -> {
            String sql=call.getArgument(0);
            if(sql.contains("payment_bank_transfers")) return List.of(Map.of("payment_deposit_id",8L,"outcome","PRIMARY"));
            return List.of(Map.of("id",8L,"booking_id",77L,"status","ESCROW_HELD"));
        });
        WalletService service = new WalletService(db, outbox, "webhook-secret", "MB", "123", "PawCare");

        Map<String, Object> result = service.processBankWebhook("Bearer webhook-secret", Map.of(
                "referenceCode", "bank-transaction-1", "content", "PAW77", "transferAmount", 50000));

        assertEquals(true, result.get("success"));
        assertEquals(true, result.get("idempotent"));
        assertEquals(8L, result.get("depositId"));
        assertTrue(result.containsKey("status"));
        verify(db, never()).update(anyString(), any(Object[].class));
        verifyNoInteractions(outbox);
    }
}
