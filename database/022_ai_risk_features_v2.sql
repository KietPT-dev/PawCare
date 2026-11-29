-- V2 keeps V1 rows readable while adding safe context/confidence metadata.
ALTER TABLE ai_risk_scores
  ADD COLUMN payment_context ENUM('BOOKING_ESCROW_PAYMENT','WALLET_TOP_UP') NULL AFTER aggregate_id,
  ADD COLUMN confidence DECIMAL(5,4) NULL AFTER risk_level;

CREATE OR REPLACE VIEW ai_training_events_v2 AS
SELECT o.id AS outbox_event_id, o.aggregate_type, o.aggregate_id, o.event_type,
       o.occurred_at, o.payload_version, o.feature_snapshot
FROM ai_scoring_outbox o
WHERE o.payload_version = 2 AND o.aggregate_type = 'PAYMENT_DEPOSIT';
