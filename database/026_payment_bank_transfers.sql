-- Idempotent bank transfer records, including extra transfers using an already paid code.
-- Existing payment_deposits and wallet ledger remain unchanged.
USE pawcare;
CREATE TABLE IF NOT EXISTS payment_bank_transfers (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  bank_tran_id VARCHAR(160) NOT NULL,
  payment_deposit_id BIGINT UNSIGNED NOT NULL,
  amount DECIMAL(14,2) NOT NULL,
  outcome ENUM('LEGACY','PRIMARY','EXTRA_WALLET') NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uk_payment_bank_transfers_bank_tran (bank_tran_id),
  KEY idx_payment_bank_transfers_deposit (payment_deposit_id),
  CONSTRAINT fk_payment_bank_transfers_deposit FOREIGN KEY (payment_deposit_id) REFERENCES payment_deposits(id)
) ENGINE=InnoDB;
-- Preserve deduplication of callbacks processed before this migration.
INSERT IGNORE INTO payment_bank_transfers(bank_tran_id,payment_deposit_id,amount,outcome)
 SELECT bank_tran_id,id,amount,'LEGACY' FROM payment_deposits WHERE bank_tran_id IS NOT NULL AND bank_tran_id<>'';
