# Bonita Admin API gaps and deployment guide

## Current API extension endpoints

Admin pages use the authenticated Bonita REST extension only:

- `GET /bonita/API/extension/bookings`
- `GET|PUT /bonita/API/extension/complaints`
- `GET|PUT|POST /bonita/API/extension/finance`
- `GET|PUT /bonita/API/extension/users`
- `GET|PUT /bonita/API/extension/providers`
- `GET|POST|PUT|DELETE /bonita/API/extension/categories`
- `GET|PUT /bonita/API/extension/ai-risk-scores`
- `GET /bonita/API/extension/ai-risk-score?id={id}`
- `GET|PUT /bonita/API/extension/ai-operational-recommendations`

The upstream service also exposes the authoritative Admin contracts below. They
are useful when extending the REST extension, but UI Designer pages must not
embed public-API credentials or call them as an anonymous substitute:

- `GET /api/v1/admin/reports/finance?from=yyyy-MM-dd&to=yyyy-MM-dd`
- `GET /api/v1/admin/withdrawals?status=PENDING|APPROVED|REJECTED`
- `PUT /api/v1/admin/withdrawals/{id}`
- `GET /api/v1/admin/disputes?status=...`
- `POST /api/v1/admin/disputes/{id}/resolve`

The `pawcare_api` permission must be assigned to the Bonita Administrator profile. The extension resolves the caller's Bonita account to `user_profiles`; only rows with `role_code=ADMIN` can read or mutate finance, dispute and back-office data.

## API gaps (do not fake these in the UI)

- Provider identity/document uploads have no REST-extension endpoint or document storage metadata. The Provider page must show the existing approval state only; it must not expose a fake document-review action.
- Booking detail does not currently expose a joined Bonita case/task id, customer/service/escrow payload in one extension response. Add a read-only `booking-detail` endpoint before rendering those fields as authoritative.
- Workflow visibility is partial: Finance records retain `bonita_case_id` when
  supplied, but the extension has no read-only endpoint that joins Bonita case,
  pending task and marketplace booking. Do not infer a task state from a wallet
  transaction or booking status.
- The public API's booking orchestration should remain the authority for status changes. Do not let generic Admin widgets submit arbitrary booking statuses.
- Conversation moderation is available to Bonita Admin through authenticated REST
  extension adapters: `GET|PUT /bonita/API/extension/conversation-reports` and
  `GET /bonita/API/extension/conversation-messages?conversation_id=...`. They mirror
  the Public API moderation contract for report filtering/pagination, state changes
  (`OPEN`, `REVIEWED`, `DISMISSED`) and audited reported-conversation reads. The
  message route rejects conversations without a report. No general inbox, message
  mutation route, token, or public-API secret is exposed to UI Designer resources.
- AI risk alerts and operational recommendations (`AdminPawCareAiAlerts` /
  `AdminPawCareAiRecommendations`) now use Bonita-session extension adapters,
  not direct calls to the bearer-token-protected Public API. The adapters return
  recommendation `payload`, reviewer display name, safe risk-score pagination
  metadata and summary counts. They are read/review tools only: they cannot
  block a payment, alter a wallet, or apply an index/partition change.
- The AI-risk adapter must expose the V2 safe score contract used by
  `AdminPawCareAiAlerts`: `payment_context`, `model_name`, `model_version`,
  `risk_score`, `risk_level`, `confidence`, `explanation_summary`, review
  fields and an allow-listed `feature_snapshot`. For payment deposits,
  `payment_context=BOOKING_ESCROW_PAYMENT` means a booking escrow payment;
  `WALLET_TOP_UP` means a wallet top-up. Keep `aggregate_type` unchanged: it is
  the filter key, not the human-facing payment label. Never add bank-account
  values, emails, raw webhook bodies or other PII to this adapter response.

## Export/import and deployment

1. Run `mvn test` at the repository root; it validates UI Designer resources and creates the Business Archive.
2. In Bonita Studio, select **BookingService 2.0** and deploy the generated process; map `Customer`, `Provider`, and `Admin` actors to their intended groups before enabling it. The task **Đặt lịch** is mapped to `PawCareBookingRequestForm`; other unmapped workflow tasks explicitly use `NONE` until their business contracts and task forms are specified.
3. Build and import the REST-extension ZIP revision that exposes the V2 fields above, then export/import `pawCareAdminThemeAssets`, `pawCareAdminAiAlerts`, `AdminPawCareAiAlertsFragment`, and `AdminPawCareAiAlerts`. The widget is intentionally session-authenticated and contains no service URL or token configuration.
4. Deploy `PawCareAdmin` application descriptor, then add/verify menu entries for Booking, Tài chính sàn, Tranh chấp and Báo cáo hội thoại.
5. Clear the browser cache (or use a private window) and reload the Bonita portal after page/widget deployments.

No passwords, access tokens, database credentials, or public-API secrets belong in UI Designer resources or exported ZIPs.
