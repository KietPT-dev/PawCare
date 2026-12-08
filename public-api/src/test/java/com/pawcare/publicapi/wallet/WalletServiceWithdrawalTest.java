package com.pawcare.publicapi.wallet;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.startsWith;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.bonita.BookingWorkflowOutbox;
import com.pawcare.publicapi.wallet.dto.WithdrawalDecisionRequest;
import com.pawcare.publicapi.web.ApiException;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

class WalletServiceWithdrawalTest {

    private static final CurrentPrincipal ADMIN = new CurrentPrincipal(3L, "ADMIN", "admin@pawcare.local");

    @Test
    void approvalKeepsReservedFundsLockedUntilManualPayout() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        stubWithdrawal(db, "PENDING", List.of());
        WalletService service = new WalletService(db, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        Map<String, Object> result = service.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("APPROVED", "verified", null));

        assertEquals("APPROVED", result.get("status"));
        verify(db).update(startsWith("UPDATE withdrawal_requests SET status='APPROVED'"), any(Object[].class));
        verify(db, never()).update(startsWith("UPDATE wallets SET"), any(Object[].class));
    }

    @Test
    void rejectionUnlocksReservedFundsBackToAvailableBalance() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        stubWithdrawal(db, "PENDING", List.of());
        WalletService service = new WalletService(db, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        Map<String, Object> result = service.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("REJECTED", "invalid bank account", null));

        assertEquals("REJECTED", result.get("status"));
        verify(db).update("UPDATE wallets SET locked_balance=?,available_balance=? WHERE id=?",
                new BigDecimal("0.00"), new BigDecimal("175000.00"), 8L);
    }

    @Test
    void processingKeepsFundsLockedAndPaidConsumesOnlyLockedFunds() {
        JdbcTemplate dbProcessing = mock(JdbcTemplate.class);
        stubWithdrawal(dbProcessing, "APPROVED", List.of());
        WalletService svc1 = new WalletService(dbProcessing, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        Map<String, Object> proc = svc1.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("PROCESSING", "queued transfer", "MANUAL-9"));
        assertEquals("PROCESSING", proc.get("status"));
        verify(dbProcessing, never()).update(startsWith("UPDATE wallets SET"), any(Object[].class));

        JdbcTemplate dbPaid = mock(JdbcTemplate.class);
        stubWithdrawal(dbPaid, "PROCESSING", List.of());
        WalletService svc2 = new WalletService(dbPaid, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        Map<String, Object> paid = svc2.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("PAID", "reconciled", "BANK-REF-9"));

        assertEquals("PAID", paid.get("status"));
        verify(dbPaid).update("UPDATE wallets SET locked_balance=? WHERE id=?", new BigDecimal("0.00"), 8L);
    }

    @Test
    void failedTransferReturnsLockedFundsToAvailableBalance() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        stubWithdrawal(db, "PROCESSING", List.of());
        WalletService service = new WalletService(db, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        Map<String, Object> result = service.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("FAILED", "bank rejected beneficiary", "BANK-ERR-9"));

        assertEquals("FAILED", result.get("status"));
        verify(db).update("UPDATE wallets SET locked_balance=?,available_balance=? WHERE id=?",
                new BigDecimal("0.00"), new BigDecimal("175000.00"), 8L);
    }

    @Test
    void duplicateSameDecisionIsIdempotentAndDoesNotMutateBalancesTwice() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        stubWithdrawal(db, "PAID", List.of(Map.of("description", "Withdrawal marked paid after manual reconciliation, request #9")));
        WalletService service = new WalletService(db, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        Map<String, Object> result = service.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("PAID", "retry", "BANK-REF-9"));

        assertEquals("PAID", result.get("status"));
        assertEquals(true, result.get("idempotent"));
        verify(db, never()).update(anyString(), any(Object[].class));
    }

    @Test
    void blocksDoubleDeductionOnLegacyPreDeductedApprovedRequest() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        stubWithdrawal(db, "APPROVED", List.of(
                Map.of("description", "Withdrawal request reserved in locked balance"),
                Map.of("description", "Withdrawal approved and paid out, request #9")));
        WalletService service = new WalletService(db, mock(BookingWorkflowOutbox.class), "secret", "MB", "1", "PawCare");

        ApiException err = assertThrows(ApiException.class, () -> service.decideWithdrawal(ADMIN, 9L,
                new WithdrawalDecisionRequest("PROCESSING", "attempt reprocess", null)));

        assertEquals(409, err.status());
        verify(db, never()).update(anyString(), any(Object[].class));
    }

    private void stubWithdrawal(JdbcTemplate db, String status, List<Map<String, Object>> ledgerRows) {
        Map<String, Object> request = Map.of("id", 9L, "wallet_id", 8L, "amount", new BigDecimal("50000.00"), "status", status);
        Map<String, Object> wallet = Map.of("id", 8L, "owner_type", "PROVIDER", "owner_id", 4L,
                "available_balance", new BigDecimal("125000.00"), "locked_balance", new BigDecimal("50000.00"));
        when(db.queryForList(anyString(), any(Object[].class))).thenAnswer(invocation -> {
            String sql = invocation.getArgument(0, String.class);
            if (sql.startsWith("SELECT * FROM withdrawal_requests")) return List.of(request);
            if (sql.startsWith("SELECT * FROM wallets WHERE id")) return List.of(wallet);
            if (sql.startsWith("SELECT description FROM wallet_transactions")) return ledgerRows;
            if (sql.startsWith("SELECT owner_profile_id FROM providers")) return List.of(Map.of("owner_profile_id", 15L));
            return List.of();
        });
    }
}
