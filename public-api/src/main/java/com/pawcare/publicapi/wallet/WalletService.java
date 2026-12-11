package com.pawcare.publicapi.wallet;

import com.pawcare.publicapi.auth.CurrentPrincipal;
import com.pawcare.publicapi.ai.AiOutboxService;
import com.pawcare.publicapi.bonita.BookingWorkflowEvent;
import com.pawcare.publicapi.bonita.BookingWorkflowOutbox;
import com.pawcare.publicapi.wallet.dto.TopUpRequest;
import com.pawcare.publicapi.wallet.dto.WithdrawRequest;
import com.pawcare.publicapi.wallet.dto.WithdrawalDecisionRequest;
import com.pawcare.publicapi.wallet.payout.LocalManualPayoutProvider;
import com.pawcare.publicapi.wallet.payout.PayoutProvider;
import com.pawcare.publicapi.web.ApiException;
import java.math.BigDecimal;
import java.math.RoundingMode;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.*;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The only component allowed to mutate wallet balances. Every mutation locks
 * the wallet row and writes an immutable wallet_transactions row in the same
 * database transaction.
 */
@Service
public class WalletService {
    private static final Logger log = LoggerFactory.getLogger(WalletService.class);
    private static final String USER = "USER";
    private static final String PROVIDER = "PROVIDER";
    private static final String PLATFORM = "PLATFORM_ADMIN";
    private static final Pattern PAYMENT_CODE = Pattern.compile("\\bPAW(\\d+)\\b", Pattern.CASE_INSENSITIVE);
    private static final Pattern AUTHORIZATION_SCHEME = Pattern.compile("^(?:apikey|bearer)\\s+(.+)$", Pattern.CASE_INSENSITIVE);

    private final JdbcTemplate db;
    private final BookingWorkflowOutbox workflowOutbox;
    private final AiOutboxService aiOutbox;
    private final String webhookToken;
    private final String qrBank;
    private final String qrAccount;
    private final String qrAccountName;
    private final PayoutProvider payoutProvider;

    @Autowired
    public WalletService(JdbcTemplate db, BookingWorkflowOutbox workflowOutbox, AiOutboxService aiOutbox, PayoutProvider payoutProvider,
            @Value("${pawcare.wallet.webhook-token:}") String webhookToken,
            @Value("${pawcare.wallet.vietqr.bank-code:}") String qrBank,
            @Value("${pawcare.wallet.vietqr.account-no:}") String qrAccount,
            @Value("${pawcare.wallet.vietqr.account-name:PawCare}") String qrAccountName) {
        this.db = db;
        this.workflowOutbox = workflowOutbox;
        this.aiOutbox = aiOutbox;
        this.webhookToken = webhookToken;
        this.qrBank = qrBank;
        this.qrAccount = qrAccount;
        this.qrAccountName = qrAccountName;
        this.payoutProvider = payoutProvider;
    }

    /**
     * Kept for focused unit tests and local integrations that do not bootstrap
     * Spring. Production always injects the explicit payout adapter above.
     */
    public WalletService(JdbcTemplate db, BookingWorkflowOutbox workflowOutbox,
            String webhookToken, String qrBank, String qrAccount, String qrAccountName) {
        this(db, workflowOutbox, null, new LocalManualPayoutProvider(), webhookToken, qrBank, qrAccount, qrAccountName);
    }

    /** Called inside booking creation's transaction. */
    public Map<String, Object> fundBooking(long customerId, long bookingId, BigDecimal amount, PaymentMethod method) {
        amount = money(amount);
        if (amount.signum() <= 0) throw new ApiException(400, "Booking amount must be positive");
        return method == PaymentMethod.WALLET
                ? holdFromWallet(customerId, bookingId, amount)
                : createVietQrDeposit(customerId, bookingId, amount);
    }

    @Transactional
    public Map<String, Object> holdFromWallet(long customerId, long bookingId, BigDecimal amount) {
        Map<String, Object> wallet = lockWallet(USER, customerId);
        BigDecimal available = money((BigDecimal) wallet.get("available_balance"));
        if (available.compareTo(amount) < 0) {
            throw new ApiException(409, "Insufficient PawCare wallet balance");
        }
        BigDecimal after = available.subtract(amount);
        db.update("UPDATE wallets SET available_balance=?, locked_balance=locked_balance+? WHERE id=?",
                after, amount, wallet.get("id"));
        transaction(wallet, bookingId, "ESCROW_HOLD", amount.negate(), available, after,
                "Escrow hold: available balance moved to locked balance for booking #" + bookingId);
        markBookingAwaitingApproval(bookingId, customerId, "Paid from PawCare wallet; escrow held");
        return Map.of("paymentMethod", "WALLET", "status", "ESCROW_HELD", "bookingId", bookingId,
                "availableBalance", after, "lockedBalance", money((BigDecimal) wallet.get("locked_balance")).add(amount));
    }

    @Transactional
    public Map<String, Object> createVietQrDeposit(long customerId, long bookingId, BigDecimal amount) {
        Map<String, Object> existing = one("SELECT * FROM payment_deposits WHERE booking_id=? FOR UPDATE", bookingId);
        if (existing != null) {
            return depositResponse(existing);
        }
        db.update("INSERT INTO payment_deposits(user_id,booking_id,payment_code,amount,status) VALUES(?,?,?,?,'CREATED')",
                customerId, bookingId, "TMP-" + UUID.randomUUID(), amount);
        long id = lastId();
        String code = "PAW" + id;
        String url = qrUrl(code, amount);
        db.update("UPDATE payment_deposits SET payment_code=?,qr_url=? WHERE id=?", code, url, id);
        if (aiOutbox != null) aiOutbox.enqueue("PAYMENT_DEPOSIT", id, "PAYMENT_DEPOSIT_CREATED", Map.of("hasBooking",true));
        return Map.of("paymentMethod", "VIETQR", "status", "PENDING_PAYMENT", "bookingId", bookingId,
                "paymentDepositId", id, "paymentCode", code, "amount", amount, "qrUrl", url);
    }

    /**
     * Handles SePay/PayOS-style payloads after a signature/token validating
     * relay. It is idempotent on bank_tran_id and performs deposit + hold as
     * one ACID transaction.
     */
    @Transactional
    public Map<String, Object> processBankWebhook(String suppliedToken, Map<String, Object> raw) {
        verifyWebhookToken(suppliedToken);
        Map<String, Object> payload = unwrap(raw);
        String bankTransactionId = first(payload, "bank_tran_id", "bankTranId", "transaction_id", "transactionId", "id", "referenceCode");
        String content = first(payload, "payment_code", "paymentCode", "content", "description", "transferContent", "orderCode");
        BigDecimal received = decimal(first(payload, "amount", "transferAmount", "amountReceived", "transfer_amount"));
        if (blank(bankTransactionId) || blank(content) || received == null || received.signum() <= 0) {
            throw new ApiException(400, "Webhook requires bank transaction id, transfer content/payment code and positive amount");
        }
        Matcher matcher = PAYMENT_CODE.matcher(content.toUpperCase(Locale.ROOT));
        if (!matcher.find()) throw new ApiException(400, "Payment code PAW{id} was not found in transfer content");
        String paymentCode = "PAW" + matcher.group(1);

        Map<String, Object> deposit = one("SELECT * FROM payment_deposits WHERE payment_code=? FOR UPDATE", paymentCode);
        if (deposit == null) throw new ApiException(404, "Payment code not found");
        long depositId=((Number)deposit.get("id")).longValue();
        Map<String,Object> seen=one("SELECT payment_deposit_id,outcome FROM payment_bank_transfers WHERE bank_tran_id=? FOR UPDATE",bankTransactionId);
        if(seen!=null) {
            if(((Number)seen.get("payment_deposit_id")).longValue()!=depositId) throw new ApiException(409,"Bank transaction belongs to another payment code");
            return Map.of("success",true,"idempotent",true,"depositId",depositId,"status",String.valueOf(deposit.get("status")),"creditedToWallet","EXTRA_WALLET".equals(seen.get("outcome")));
        }
        if(deposit.get("bank_tran_id")!=null && !bankTransactionId.equals(String.valueOf(deposit.get("bank_tran_id")))) {
            db.update("INSERT INTO payment_bank_transfers(bank_tran_id,payment_deposit_id,amount,outcome) VALUES(?,?,?,'EXTRA_WALLET')",bankTransactionId,depositId,money(received));
            long customer=((Number)deposit.get("user_id")).longValue();
            Map<String,Object> wallet=lockWallet(USER,customer);
            BigDecimal before=money((BigDecimal)wallet.get("available_balance")),after=before.add(money(received));
            db.update("UPDATE wallets SET available_balance=? WHERE id=?",after,wallet.get("id"));
            Long booking=deposit.get("booking_id")==null?null:((Number)deposit.get("booking_id")).longValue();
            transaction(wallet,booking,"DEPOSIT",money(received),before,after,"Additional VietQR transfer credited to wallet: "+bankTransactionId);
            db.update("INSERT INTO notifications(recipient_profile_id,title,content,notification_type,reference_type,reference_id) VALUES(?,?,?,?,?,?)",customer,"Tiền đã được cộng vào ví","Khoản chuyển bổ sung cho mã "+paymentCode+" đã được cộng vào ví PawCare.","WALLET","PAYMENT_DEPOSIT",depositId);
            if(aiOutbox!=null) aiOutbox.enqueue("PAYMENT_DEPOSIT",depositId,"PAYMENT_DEPOSIT_EXTRA_PAID",Map.of("hasBooking",booking!=null));
            return Map.of("success",true,"idempotent",false,"depositId",depositId,"status",String.valueOf(deposit.get("status")),"creditedToWallet",true);
        }
        if ("ESCROW_HELD".equals(deposit.get("status")) || "PAID".equals(deposit.get("status"))) {
            throw new ApiException(409,"Payment has no recorded bank transaction; manual reconciliation required", "PAYMENT_RECONCILIATION_REQUIRED", Map.of());
        }
        BigDecimal expected = money((BigDecimal) deposit.get("amount"));
        if (money(received).compareTo(expected) != 0) throw new ApiException(409, "Transferred amount does not match payment deposit");
        db.update("INSERT INTO payment_bank_transfers(bank_tran_id,payment_deposit_id,amount,outcome) VALUES(?,?,?,'PRIMARY')",bankTransactionId,depositId,expected);

        long userId = ((Number) deposit.get("user_id")).longValue();
        if (deposit.get("booking_id") == null) {
            Map<String, Object> wallet = lockWallet(USER, userId);
            BigDecimal before = money((BigDecimal) wallet.get("available_balance"));
            BigDecimal after = before.add(expected);
            db.update("UPDATE wallets SET available_balance=? WHERE id=?", after, wallet.get("id"));
            transaction(wallet, null, "DEPOSIT", expected, before, after,
                    "VietQR wallet top-up " + bankTransactionId + " for " + paymentCode);
            db.update("UPDATE payment_deposits SET bank_tran_id=?,status='PAID' WHERE id=?", bankTransactionId, deposit.get("id"));
            if (aiOutbox != null) aiOutbox.enqueue("PAYMENT_DEPOSIT", ((Number) deposit.get("id")).longValue(), "PAYMENT_DEPOSIT_PAID", Map.of("hasBooking",false));
            return Map.of("success", true, "idempotent", false, "depositId", deposit.get("id"), "status", "PAID");
        }
        long bookingId = ((Number) deposit.get("booking_id")).longValue();
        Map<String, Object> booking = one("SELECT * FROM bookings WHERE id=? FOR UPDATE", bookingId);
        if (booking == null) {
            throw new ApiException(409, "Booking is no longer waiting for this payment");
        }
        // Evaluate the deadline after the row lock is acquired. CURRENT_TIMESTAMP
        // is fixed at statement start, which may precede a long lock wait.
        Integer expired=db.queryForObject("SELECT (payment_hold_expires_at IS NOT NULL AND payment_hold_expires_at<=CURRENT_TIMESTAMP) FROM bookings WHERE id=?",Integer.class,bookingId);
        boolean timedOut=expired!=null && expired!=0;
        String bookingStatus=String.valueOf(booking.get("status"));
        if ("PENDING_PAYMENT".equals(bookingStatus) && timedOut) {
            db.update("UPDATE bookings SET status='EXPIRED',cancel_reason='Payment hold expired' WHERE id=? AND status='PENDING_PAYMENT'",bookingId);
            db.update("INSERT INTO booking_status_history(booking_id,previous_status,new_status,note) VALUES(?,'PENDING_PAYMENT','EXPIRED','Payment hold expired')",bookingId);
            bookingStatus="EXPIRED";
        }
        if ("EXPIRED".equals(bookingStatus) || "CANCELLED".equals(bookingStatus)) {
            Map<String,Object> wallet=lockWallet(USER,userId);
            BigDecimal before=money((BigDecimal)wallet.get("available_balance"));
            BigDecimal after=before.add(expected);
            db.update("UPDATE wallets SET available_balance=? WHERE id=?",after,wallet.get("id"));
            transaction(wallet,bookingId,"DEPOSIT",expected,before,after,"Late VietQR payment credited to wallet for booking #"+bookingId);
            db.update("UPDATE payment_deposits SET bank_tran_id=?,status='PAID' WHERE id=?",bankTransactionId,deposit.get("id"));
            db.update("INSERT INTO notifications(recipient_profile_id,title,content,notification_type,reference_type,reference_id) VALUES(?,?,?,?,?,?)",userId,"Tiền đã được cộng vào ví","Booking #"+bookingId+" đã hết hạn hoặc bị hủy. Khoản chuyển được cộng vào ví PawCare.","BOOKING_STATUS","BOOKING",bookingId);
            if(aiOutbox!=null) aiOutbox.enqueue("PAYMENT_DEPOSIT",((Number)deposit.get("id")).longValue(),"PAYMENT_DEPOSIT_PAID",Map.of("hasBooking",true));
            return Map.of("success",true,"idempotent",false,"depositId",deposit.get("id"),"bookingId",bookingId,"status","PAID","creditedToWallet",true);
        }
        if (!"PENDING_PAYMENT".equals(bookingStatus)) throw new ApiException(409,"Booking is no longer waiting for this payment");
        Map<String, Object> wallet = lockWallet(USER, userId);
        BigDecimal beforeDeposit = money((BigDecimal) wallet.get("available_balance"));
        BigDecimal credited = beforeDeposit.add(expected);
        db.update("UPDATE wallets SET available_balance=? WHERE id=?", credited, wallet.get("id"));
        transaction(wallet, bookingId, "DEPOSIT", expected, beforeDeposit, credited,
                "VietQR bank deposit " + bankTransactionId + " for " + paymentCode);

        BigDecimal afterHold = credited.subtract(expected);
        db.update("UPDATE wallets SET available_balance=?, locked_balance=locked_balance+? WHERE id=?",
                afterHold, expected, wallet.get("id"));
        transaction(wallet, bookingId, "ESCROW_HOLD", expected.negate(), credited, afterHold,
                "Escrow hold after VietQR deposit for booking #" + bookingId);
        db.update("UPDATE payment_deposits SET bank_tran_id=?,status='ESCROW_HELD' WHERE id=?", bankTransactionId, deposit.get("id"));
        if (aiOutbox != null) aiOutbox.enqueue("PAYMENT_DEPOSIT", ((Number) deposit.get("id")).longValue(), "PAYMENT_DEPOSIT_PAID", Map.of("hasBooking",true));
        markBookingAwaitingApproval(bookingId, userId, "VietQR received; escrow held");
        return Map.of("success", true, "idempotent", false, "depositId", deposit.get("id"),
                "bookingId", bookingId, "status", "ESCROW_HELD");
    }

    /** Releases a funded booking exactly once. Safe to call for rejected/cancelled bookings. */
    @Transactional
    public void releaseEscrowForBooking(long bookingId, String reason) {
        Map<String, Object> booking = one("SELECT * FROM bookings WHERE id=? FOR UPDATE", bookingId);
        if (booking == null) throw new ApiException(404, "Booking not found");
        Map<String, Object> hold = one("SELECT id FROM wallet_transactions WHERE booking_id=? AND type='ESCROW_HOLD' FOR UPDATE", bookingId);
        if (hold == null || one("SELECT id FROM wallet_transactions WHERE booking_id=? AND type='ESCROW_RELEASE' AND description LIKE 'Escrow released%'", bookingId) != null) return;

        long customerId = ((Number) booking.get("customer_profile_id")).longValue();
        BigDecimal amount = money((BigDecimal) booking.get("estimated_price"));
        Map<String, Object> wallet = lockWallet(USER, customerId);
        BigDecimal locked = money((BigDecimal) wallet.get("locked_balance"));
        if (locked.compareTo(amount) < 0) throw new IllegalStateException("Escrow ledger is inconsistent for booking " + bookingId);
        BigDecimal available = money((BigDecimal) wallet.get("available_balance"));
        BigDecimal after = available.add(amount);
        db.update("UPDATE wallets SET available_balance=?,locked_balance=? WHERE id=?", after, locked.subtract(amount), wallet.get("id"));
        transaction(wallet, bookingId, "ESCROW_RELEASE", amount, available, after, "Escrow released: " + reason);
        db.update("UPDATE payment_deposits SET status='EXPIRED' WHERE booking_id=? AND status='ESCROW_HELD'", bookingId);
    }

    /** Transfers one held amount to provider and platform only after completion. */
    @Transactional
    public void settleCompletedBooking(long bookingId) {
        Map<String, Object> booking = one("SELECT * FROM bookings WHERE id=? FOR UPDATE", bookingId);
        if (booking == null || !"COMPLETED".equals(booking.get("status"))) throw new ApiException(409, "Only completed bookings can be settled");
        if (one("SELECT id FROM wallet_transactions WHERE booking_id=? AND type='PROVIDER_PAYOUT'", bookingId) != null) return;
        if (one("SELECT id FROM wallet_transactions WHERE booking_id=? AND type='ESCROW_HOLD'", bookingId) == null) return; // legacy/unpaid booking

        BigDecimal amount = money((BigDecimal) booking.get("estimated_price"));
        BigDecimal fee = amount.multiply(new BigDecimal("0.10")).setScale(2, RoundingMode.HALF_UP);
        BigDecimal payout = amount.subtract(fee);
        Map<String, Object> customer = lockWallet(USER, ((Number) booking.get("customer_profile_id")).longValue());
        Map<String, Object> provider = lockWallet(PROVIDER, ((Number) booking.get("provider_id")).longValue());
        Map<String, Object> platform = lockWallet(PLATFORM, 0L);
        BigDecimal customerLocked = money((BigDecimal) customer.get("locked_balance"));
        if (customerLocked.compareTo(amount) < 0) throw new IllegalStateException("Escrow ledger is inconsistent for booking " + bookingId);
        db.update("UPDATE wallets SET locked_balance=? WHERE id=?", customerLocked.subtract(amount), customer.get("id"));
        transaction(customer, bookingId, "ESCROW_RELEASE", amount.negate(), customerLocked, customerLocked.subtract(amount),
                "Escrow consumed for completed booking #" + bookingId);

        BigDecimal providerBefore = money((BigDecimal) provider.get("available_balance"));
        db.update("UPDATE wallets SET available_balance=? WHERE id=?", providerBefore.add(payout), provider.get("id"));
        transaction(provider, bookingId, "PROVIDER_PAYOUT", payout, providerBefore, providerBefore.add(payout),
                "Provider payout (90%) for booking #" + bookingId);

        BigDecimal platformBefore = money((BigDecimal) platform.get("available_balance"));
        db.update("UPDATE wallets SET available_balance=? WHERE id=?", platformBefore.add(fee), platform.get("id"));
        transaction(platform, bookingId, "COMMISSION_FEE", fee, platformBefore, platformBefore.add(fee),
                "Platform commission (10%) for booking #" + bookingId);
    }

    public Map<String, Object> myWallet(CurrentPrincipal principal) {
        Map<String, Object> wallet = ensureWallet(ownerType(principal), ownerId(principal));
        return walletView(wallet);
    }

    public List<Map<String, Object>> myTransactions(CurrentPrincipal principal) {
        Map<String, Object> wallet = ensureWallet(ownerType(principal), ownerId(principal));
        return db.queryForList("SELECT * FROM wallet_transactions WHERE wallet_id=? ORDER BY created_at DESC,id DESC", wallet.get("id"));
    }

    /** Read-only view used by the Provider portal; balance mutations stay in this service. */
    public Map<String, Object> providerOverview(CurrentPrincipal principal) {
        requireProvider(principal);
        long providerId = ownerId(principal);
        Map<String,Object> wallet = ensureWallet(PROVIDER, providerId);
        Map<String,Object> pending = one("SELECT COALESCE(SUM(estimated_price * 0.90),0) amount FROM bookings WHERE provider_id=? AND status IN ('PENDING_APPROVAL','CONFIRMED','CHECKED_IN','IN_SERVICE','SERVICE_DONE')", providerId);
        Map<String,Object> earned = one("SELECT COALESCE(SUM(amount),0) amount FROM wallet_transactions WHERE wallet_id=? AND type='PROVIDER_PAYOUT'", wallet.get("id"));
        Map<String,Object> result = walletView(wallet);
        result.put("pendingRevenue", pending.get("amount"));
        result.put("totalEarned", earned.get("amount"));
        return result;
    }

    public List<Map<String,Object>> providerPayouts(CurrentPrincipal principal) {
        requireProvider(principal);
        Map<String,Object> wallet = ensureWallet(PROVIDER, ownerId(principal));
        return db.queryForList("SELECT t.*,b.estimated_price gross_amount,u.full_name customer_name,s.name service_name FROM wallet_transactions t JOIN bookings b ON b.id=t.booking_id JOIN user_profiles u ON u.id=b.customer_profile_id JOIN services s ON s.id=b.service_id WHERE t.wallet_id=? AND t.type='PROVIDER_PAYOUT' ORDER BY t.created_at DESC,t.id DESC", wallet.get("id"));
    }

    public List<Map<String,Object>> providerWithdrawals(CurrentPrincipal principal) {
        requireProvider(principal);
        Map<String,Object> wallet = ensureWallet(PROVIDER, ownerId(principal));
        return db.queryForList("SELECT * FROM withdrawal_requests WHERE wallet_id=? ORDER BY created_at DESC,id DESC", wallet.get("id"));
    }

    @Transactional
    public Map<String, Object> createTopUp(CurrentPrincipal principal, TopUpRequest request) {
        if (request == null || request.amount() == null || request.amount().signum() <= 0) throw new ApiException(400, "A positive top-up amount is required");
        if (!"CUSTOMER".equals(principal.role())) throw new ApiException(403, "Only customer wallets can be topped up");
        BigDecimal amount = money(request.amount());
        db.update("INSERT INTO payment_deposits(user_id,booking_id,payment_code,amount,status) VALUES(?,NULL,?,?, 'CREATED')", principal.profileId(), "TMP-" + UUID.randomUUID(), amount);
        long id = lastId();
        String code = "PAW" + id;
        db.update("UPDATE payment_deposits SET payment_code=?,qr_url=? WHERE id=?", code, qrUrl(code, amount), id);
        if (aiOutbox != null) aiOutbox.enqueue("PAYMENT_DEPOSIT", id, "PAYMENT_DEPOSIT_CREATED", Map.of("hasBooking",false));
        return depositResponse(requireDepositForUser(principal.profileId(), id));
    }

    public Map<String, Object> topUpStatus(CurrentPrincipal principal, long id) {
        return depositResponse(requireDepositForUser(principal.profileId(), id));
    }

    @Transactional
    public Map<String, Object> requestWithdrawal(CurrentPrincipal principal, WithdrawRequest request) {
        requireProvider(principal);
        validateWithdraw(request);
        Map<String, Object> wallet = lockWallet(ownerType(principal), ownerId(principal));
        BigDecimal amount = money(request.amount());
        BigDecimal available = money((BigDecimal) wallet.get("available_balance"));
        if (available.compareTo(amount) < 0) throw new ApiException(409, "Insufficient available wallet balance");
        BigDecimal after = available.subtract(amount);
        db.update("UPDATE wallets SET available_balance=?,locked_balance=locked_balance+? WHERE id=?", after, amount, wallet.get("id"));
        transaction(wallet, null, "WITHDRAWAL", amount.negate(), available, after, "Withdrawal request reserved in locked balance");
        db.update("INSERT INTO withdrawal_requests(wallet_id,amount,bank_name,bank_account_no,bank_account_name,bonita_case_id,status) VALUES(?,?,?,?,?,?, 'PENDING')",
                wallet.get("id"), amount, clean(request.bankName()), clean(request.bankAccountNo()), clean(request.bankAccountName()), request.bonitaCaseId());
        long id=lastId(); if(aiOutbox!=null) aiOutbox.enqueue("WITHDRAWAL_REQUEST",id,"WITHDRAWAL_REQUESTED",Map.of("amount",amount));
        return Map.of("success", true, "id", id, "status", "PENDING", "amount", amount);
    }

    public List<Map<String, Object>> listWithdrawals(CurrentPrincipal principal, String status) {
        requireAdmin(principal);
        if (blank(status)) return db.queryForList("SELECT wr.*,w.owner_type,w.owner_id FROM withdrawal_requests wr JOIN wallets w ON w.id=wr.wallet_id ORDER BY wr.created_at DESC");
        return db.queryForList("SELECT wr.*,w.owner_type,w.owner_id FROM withdrawal_requests wr JOIN wallets w ON w.id=wr.wallet_id WHERE wr.status=? ORDER BY wr.created_at DESC", status.toUpperCase(Locale.ROOT));
    }

    @Transactional
    public Map<String, Object> decideWithdrawal(CurrentPrincipal principal, long id, WithdrawalDecisionRequest request) {
        requireAdmin(principal);
        String rawDecision = request == null ? null : clean(request.status());
        if (blank(rawDecision)) throw new ApiException(400, "Withdrawal status is required");
        String decision = rawDecision.toUpperCase(Locale.ROOT);
        if (!List.of("APPROVED", "REJECTED", "PROCESSING", "PAID", "FAILED").contains(decision)) {
            throw new ApiException(400, "Unsupported withdrawal status");
        }
        Map<String, Object> withdrawal = one("SELECT * FROM withdrawal_requests WHERE id=? FOR UPDATE", id);
        if (withdrawal == null) throw new ApiException(404, "Withdrawal request not found");
        String current = String.valueOf(withdrawal.get("status")).toUpperCase(Locale.ROOT);

        // Idempotent retry: re-submitting the already-applied state never mutates balances or duplicates ledger rows.
        if (current.equals(decision)) {
            Map<String, Object> idempotentResult = new LinkedHashMap<>();
            idempotentResult.put("success", true);
            idempotentResult.put("id", id);
            idempotentResult.put("status", current);
            idempotentResult.put("idempotent", true);
            return idempotentResult;
        }

        if (!isValidWithdrawalTransition(current, decision)) {
            throw new ApiException(409, "Invalid withdrawal transition from " + current + " to " + decision);
        }

        Map<String, Object> wallet = lockWalletById(((Number) withdrawal.get("wallet_id")).longValue());
        if (wallet == null) throw new ApiException(404, "Wallet not found for withdrawal request");
        long walletId = ((Number) wallet.get("id")).longValue();
        if (hasTerminalWithdrawalLedgerEntry(walletId, id)) {
            throw new ApiException(409,
                    "Withdrawal request #" + id + " already has a settlement/refund ledger entry and requires manual reconciliation");
        }

        BigDecimal amount = money((BigDecimal) withdrawal.get("amount"));
        BigDecimal locked = money((BigDecimal) wallet.get("locked_balance"));
        if (locked.compareTo(amount) < 0) {
            throw new ApiException(409, "Reserved locked balance is insufficient for withdrawal request #" + id);
        }

        String adminNote = clean(request.adminNote());
        if (blank(adminNote)) adminNote = null;
        String suppliedRef = clean(request.payoutReference());
        if (blank(suppliedRef)) suppliedRef = null;

        if ("APPROVED".equals(decision)) {
            db.update(
                    "UPDATE withdrawal_requests SET status='APPROVED',admin_note=COALESCE(?,admin_note),reviewed_by_profile_id=?,reviewed_at=CURRENT_TIMESTAMP WHERE id=?",
                    adminNote, principal.profileId(), id);
            auditWithdrawal(principal.profileId(), id, amount, decision);
            notifyWithdrawal(wallet, id, "Yêu cầu rút tiền #" + id + " đã được duyệt và đang chờ chuyển khoản thủ công.");
        } else if ("REJECTED".equals(decision)) {
            BigDecimal available = money((BigDecimal) wallet.get("available_balance"));
            db.update("UPDATE wallets SET locked_balance=?,available_balance=? WHERE id=?",
                    locked.subtract(amount), available.add(amount), walletId);
            transaction(wallet, null, "WITHDRAWAL", amount, available, available.add(amount),
                    "Withdrawal rejected; amount returned, request #" + id);
            db.update(
                    "UPDATE withdrawal_requests SET status='REJECTED',admin_note=COALESCE(?,admin_note),reviewed_by_profile_id=?,reviewed_at=CURRENT_TIMESTAMP WHERE id=?",
                    adminNote, principal.profileId(), id);
            auditWithdrawal(principal.profileId(), id, amount, decision);
            notifyWithdrawal(wallet, id, "Yêu cầu rút tiền #" + id + " bị từ chối; số dư đã được hoàn lại vào ví.");
        } else if ("PROCESSING".equals(decision)) {
            String reference = suppliedRef;
            if (reference == null) {
                Object existingRef = withdrawal.get("payout_reference");
                if (existingRef != null && !String.valueOf(existingRef).isBlank()) {
                    reference = String.valueOf(existingRef).trim();
                } else {
                    PayoutProvider.PayoutSubmission submitted =
                            payoutProvider.submit(new PayoutProvider.PayoutInstruction(id, amount));
                    reference = submitted.reference();
                }
            }
            db.update(
                    "UPDATE withdrawal_requests SET status='PROCESSING',payout_reference=?,processing_at=CURRENT_TIMESTAMP,admin_note=COALESCE(?,admin_note) WHERE id=?",
                    reference, adminNote, id);
            auditWithdrawal(principal.profileId(), id, amount, decision);
            notifyWithdrawal(wallet, id, "Yêu cầu rút tiền #" + id + " đang chờ chuyển khoản và đối soát thủ công.");
        } else if ("PAID".equals(decision)) {
            db.update("UPDATE wallets SET locked_balance=? WHERE id=?", locked.subtract(amount), walletId);
            transaction(wallet, null, "WITHDRAWAL", amount.negate(), locked, locked.subtract(amount),
                    "Withdrawal marked paid after manual reconciliation, request #" + id);
            db.update(
                    "UPDATE withdrawal_requests SET status='PAID',payout_reference=COALESCE(?,payout_reference),paid_at=CURRENT_TIMESTAMP,admin_note=COALESCE(?,admin_note) WHERE id=?",
                    suppliedRef, adminNote, id);
            auditWithdrawal(principal.profileId(), id, amount, decision);
            notifyWithdrawal(wallet, id, "Yêu cầu rút tiền #" + id + " đã được chi trả và đối soát hoàn tất.");
        } else if ("FAILED".equals(decision)) {
            BigDecimal available = money((BigDecimal) wallet.get("available_balance"));
            db.update("UPDATE wallets SET locked_balance=?,available_balance=? WHERE id=?",
                    locked.subtract(amount), available.add(amount), walletId);
            transaction(wallet, null, "WITHDRAWAL", amount, available, available.add(amount),
                    "Withdrawal failed; amount returned, request #" + id);
            db.update(
                    "UPDATE withdrawal_requests SET status='FAILED',payout_reference=COALESCE(?,payout_reference),failed_at=CURRENT_TIMESTAMP,admin_note=COALESCE(?,admin_note) WHERE id=?",
                    suppliedRef, adminNote, id);
            auditWithdrawal(principal.profileId(), id, amount, decision);
            notifyWithdrawal(wallet, id, "Yêu cầu rút tiền #" + id + " chi trả không thành công; số dư đã được hoàn lại vào ví.");
        }
        return Map.of("success", true, "id", id, "status", decision);
    }

    private static boolean isValidWithdrawalTransition(String current, String decision) {
        return switch (current) {
            case "PENDING" -> "APPROVED".equals(decision) || "REJECTED".equals(decision);
            case "APPROVED" -> "PROCESSING".equals(decision) || "FAILED".equals(decision);
            case "PROCESSING" -> "PAID".equals(decision) || "FAILED".equals(decision);
            default -> false;
        };
    }

    private boolean hasTerminalWithdrawalLedgerEntry(long walletId, long requestId) {
        Pattern requestRefPattern = Pattern.compile(
                "(?i).*\\b(?:request\\s*#|yeu\\s*cau\\s*)" + requestId + "(?!\\d).*");
        for (Map<String, Object> row : db.queryForList(
                "SELECT description FROM wallet_transactions WHERE wallet_id=? AND type='WITHDRAWAL'", walletId)) {
            String desc = row.get("description") == null ? "" : String.valueOf(row.get("description"));
            String lower = desc.toLowerCase(Locale.ROOT);
            if (lower.contains("reserved in locked balance")) {
                continue;
            }
            if (requestRefPattern.matcher(desc).matches()) {
                return true;
            }
        }
        return false;
    }

    private void auditWithdrawal(long actor, long id, BigDecimal amount, String decision) {
        db.update("INSERT INTO audit_logs(actor_profile_id,action_type,entity_type,entity_id,details_json) VALUES(?,?,?, ?,CAST(? AS JSON))",
                actor, "WITHDRAWAL_" + decision, "WITHDRAWAL", id,
                "{\"amount\":\"" + amount.toPlainString() + "\",\"decision\":\"" + decision + "\"}");
    }
    private void notifyWithdrawal(Map<String,Object> wallet, long id, String message) {
        Long ownerProfile = walletOwnerProfile(wallet);
        if (ownerProfile != null) {
            db.update("INSERT INTO notifications(recipient_profile_id,title,content,notification_type,reference_type,reference_id) VALUES(?,?,?,?,?,?)",
                    ownerProfile, "Cập nhật yêu cầu rút tiền", message, "WITHDRAWAL", "WITHDRAWAL", id);
        }
    }

    /** Releases bookings that never reached provider approval before their appointment. */
    @Scheduled(fixedDelayString = "${pawcare.wallet.expiry-check-ms:900000}")
    public void releaseExpiredEscrows() {
        for (Map<String, Object> row : db.queryForList("SELECT id FROM bookings WHERE status='PENDING_APPROVAL' AND booking_start < CURRENT_TIMESTAMP")) {
            try {
                expireBooking(((Number) row.get("id")).longValue());
            } catch (RuntimeException error) {
                // One corrupt record must not stop the next expiry pass.
                log.error("Could not release expired escrow for booking {}", row.get("id"), error);
            }
        }
    }

    @Transactional
    public void expireBooking(long bookingId) {
        Map<String, Object> booking = one("SELECT * FROM bookings WHERE id=? FOR UPDATE", bookingId);
        if (booking == null || !"PENDING_APPROVAL".equals(booking.get("status"))) return;
        releaseEscrowForBooking(bookingId, "booking expired before provider approval");
        db.update("UPDATE bookings SET status='EXPIRED',cancel_reason='Expired before provider approval' WHERE id=?", bookingId);
        db.update("INSERT INTO booking_status_history(booking_id,previous_status,new_status,note) VALUES(?,?,?,?)", bookingId, "PENDING_APPROVAL", "EXPIRED", "Escrow released automatically after expiry");
        workflowOutbox.enqueue(bookingId, BookingWorkflowEvent.EXPIRED, Map.of("reason", "approval deadline expired"));
    }

    private void markBookingAwaitingApproval(long bookingId, long customerId, String note) {
        db.update("UPDATE bookings SET status='PENDING_APPROVAL' WHERE id=?", bookingId);
        db.update("INSERT INTO booking_status_history(booking_id,previous_status,new_status,changed_by_profile_id,note) VALUES(?,?,?,?,?)",
                bookingId, "PENDING_PAYMENT", "PENDING_APPROVAL", customerId, note);
        Map<String, Object> provider = one("SELECT p.owner_profile_id FROM bookings b JOIN providers p ON p.id=b.provider_id WHERE b.id=?", bookingId);
        if (provider != null) {
            db.update("INSERT INTO notifications(recipient_profile_id,title,content,notification_type,reference_type,reference_id) VALUES(?,?,?,?,?,?)",
                    provider.get("owner_profile_id"), "Booking chờ duyệt", "Booking #" + bookingId + " đã thanh toán và chờ bạn duyệt.", "BOOKING_STATUS", "BOOKING", bookingId);
        }
        workflowOutbox.enqueue(bookingId, BookingWorkflowEvent.START, Map.of("bookingId", bookingId));
        if (aiOutbox != null) aiOutbox.enqueue("BOOKING", bookingId, "BOOKING_FUNDED", Map.of("paymentState","FUNDED"));
    }

    private Map<String, Object> lockWallet(String ownerType, long ownerId) {
        ensureWallet(ownerType, ownerId);
        return one("SELECT * FROM wallets WHERE owner_type=? AND owner_id=? FOR UPDATE", ownerType, ownerId);
    }

    private Map<String, Object> lockWalletById(long id) { return one("SELECT * FROM wallets WHERE id=? FOR UPDATE", id); }
    private Long walletOwnerProfile(Map<String, Object> wallet) {
        String type = String.valueOf(wallet.get("owner_type"));
        long ownerId = ((Number) wallet.get("owner_id")).longValue();
        if (USER.equals(type)) return ownerId;
        if (PROVIDER.equals(type)) {
            Map<String,Object> provider = one("SELECT owner_profile_id FROM providers WHERE id=?", ownerId);
            return provider == null || provider.get("owner_profile_id") == null ? null
                    : ((Number) provider.get("owner_profile_id")).longValue();
        }
        return null;
    }
    private Map<String, Object> ensureWallet(String ownerType, long ownerId) {
        db.update("INSERT IGNORE INTO wallets(owner_type,owner_id,available_balance,locked_balance) VALUES(?,?,0,0)", ownerType, ownerId);
        return one("SELECT * FROM wallets WHERE owner_type=? AND owner_id=?", ownerType, ownerId);
    }

    private void transaction(Map<String, Object> wallet, Long bookingId, String type, BigDecimal amount,
                             BigDecimal before, BigDecimal after, String description) {
        db.update("INSERT INTO wallet_transactions(wallet_id,booking_id,type,amount,balance_before,balance_after,description) VALUES(?,?,?,?,?,?,?)",
                wallet.get("id"), bookingId, type, money(amount), money(before), money(after), description);
        if (aiOutbox != null) {
            long id=lastId();
            aiOutbox.enqueue("WALLET_TRANSACTION", id, type, Map.of("transactionType",type,"hasBooking",bookingId!=null));
        }
    }

    private Map<String, Object> walletView(Map<String, Object> wallet) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("id", wallet.get("id")); result.put("ownerType", wallet.get("owner_type")); result.put("ownerId", wallet.get("owner_id"));
        result.put("availableBalance", wallet.get("available_balance")); result.put("lockedBalance", wallet.get("locked_balance")); result.put("updatedAt", wallet.get("updated_at"));
        return result;
    }
    private Map<String, Object> depositResponse(Map<String, Object> deposit) {
        Map<String, Object> response = new LinkedHashMap<>();
        response.put("paymentMethod", "VIETQR");
        response.put("status", deposit.get("status"));
        response.put("bookingId", deposit.get("booking_id"));
        response.put("paymentDepositId", deposit.get("id"));
        response.put("paymentCode", deposit.get("payment_code"));
        response.put("amount", deposit.get("amount"));
        response.put("qrUrl", Optional.ofNullable(deposit.get("qr_url")).orElse(""));
        return response;
    }
    private Map<String, Object> requireDepositForUser(long userId, long id) {
        Map<String, Object> deposit = one("SELECT * FROM payment_deposits WHERE id=? AND user_id=?", id, userId);
        if (deposit == null) throw new ApiException(404, "Top-up deposit not found");
        return deposit;
    }
    private String qrUrl(String code, BigDecimal amount) {
        if (blank(qrBank) || blank(qrAccount)) return "";
        return "https://img.vietqr.io/image/" + qrBank + "-" + qrAccount + "-compact2.png?amount=" + amount.setScale(0, RoundingMode.HALF_UP).toPlainString()
                + "&addInfo=" + java.net.URLEncoder.encode(code, StandardCharsets.UTF_8)
                + "&accountName=" + java.net.URLEncoder.encode(qrAccountName, StandardCharsets.UTF_8);
    }
    private Map<String, Object> unwrap(Map<String, Object> raw) {
        Object data = raw.get("data");
        if (data instanceof Map<?, ?> map) {
            Map<String, Object> merged = new LinkedHashMap<>(raw);
            map.forEach((k, v) -> merged.put(String.valueOf(k), v));
            return merged;
        }
        return raw;
    }
    private String first(Map<String, Object> data, String... keys) { for (String k : keys) if (data.get(k) != null) return String.valueOf(data.get(k)); return null; }
    private BigDecimal decimal(String value) { try { return blank(value) ? null : new BigDecimal(value.replace(",", "")); } catch (NumberFormatException e) { return null; } }
    static String normalizeWebhookToken(String token) {
        if (token == null) return "";
        String cleaned = token.trim();
        Matcher scheme = AUTHORIZATION_SCHEME.matcher(cleaned);
        return scheme.matches() ? scheme.group(1).trim() : cleaned;
    }

    private void verifyWebhookToken(String supplied) {
        String expected = normalizeWebhookToken(webhookToken);
        String received = normalizeWebhookToken(supplied);
        if (blank(expected)) throw new ApiException(503, "Payment webhook token is not configured");
        if (blank(received) || !MessageDigest.isEqual(
                expected.getBytes(StandardCharsets.UTF_8), received.getBytes(StandardCharsets.UTF_8))) {
            throw new ApiException(401, "Invalid payment webhook token");
        }
    }
    private String ownerType(CurrentPrincipal p) { return "PROVIDER".equals(p.role()) ? PROVIDER : "ADMIN".equals(p.role()) ? PLATFORM : USER; }
    private long ownerId(CurrentPrincipal p) { return "PROVIDER".equals(p.role()) ? ((Number) requireOne("SELECT id FROM providers WHERE owner_profile_id=?", p.profileId()).get("id")).longValue() : "ADMIN".equals(p.role()) ? 0L : p.profileId(); }
    private void requireAdmin(CurrentPrincipal p) { if (!"ADMIN".equals(p.role())) throw new ApiException(403, "Admin account required"); }
    private void requireProvider(CurrentPrincipal p) { if (!"PROVIDER".equals(p.role())) throw new ApiException(403, "Provider account required"); }
    private void validateWithdraw(WithdrawRequest r) { if (r == null || r.amount() == null || r.amount().signum() <= 0 || blank(r.bankName()) || blank(r.bankAccountNo()) || blank(r.bankAccountName())) throw new ApiException(400, "amount and bank information are required"); }
    private Map<String, Object> requireOne(String sql, Object... args) { Map<String, Object> x = one(sql, args); if (x == null) throw new ApiException(404, "Required record not found"); return x; }
    private Map<String, Object> one(String sql, Object... args) { List<Map<String, Object>> rows = db.queryForList(sql, args); return rows.isEmpty() ? null : rows.get(0); }
    private long lastId() { return db.queryForObject("SELECT LAST_INSERT_ID()", Long.class); }
    private BigDecimal money(BigDecimal value) { return value == null ? BigDecimal.ZERO.setScale(2) : value.setScale(2, RoundingMode.HALF_UP); }
    private boolean blank(String value) { return value == null || value.isBlank(); }
    private String clean(String value) { return value == null ? null : value.trim(); }
}
