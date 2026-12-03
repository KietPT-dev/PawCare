-- Private dispute correspondence. Apply after 022; preserves existing complaints.
CREATE TABLE IF NOT EXISTS dispute_messages (
 id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
 complaint_id BIGINT UNSIGNED NOT NULL,
 sender_profile_id BIGINT UNSIGNED NOT NULL,
 sender_role VARCHAR(16) NOT NULL,
 audience VARCHAR(16) NOT NULL,
 message_type VARCHAR(16) NOT NULL,
 content VARCHAR(5000) NOT NULL,
 client_message_id VARCHAR(80) NOT NULL,
 payload_hash CHAR(64) NOT NULL,
 created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE KEY uk_dispute_message_retry (complaint_id,sender_profile_id,client_message_id,audience),
 KEY idx_dispute_messages_view (complaint_id,audience,id),
 FOREIGN KEY (complaint_id) REFERENCES complaints(id),
 FOREIGN KEY (sender_profile_id) REFERENCES user_profiles(id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
CREATE TABLE IF NOT EXISTS dispute_attachments (
 id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
 message_id BIGINT UNSIGNED NOT NULL,
 filename VARCHAR(255) NOT NULL,
 media_type VARCHAR(40) NOT NULL,
 byte_size INT UNSIGNED NOT NULL,
 content LONGBLOB NOT NULL,
 created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
 KEY idx_dispute_attachments_message (message_id),
 FOREIGN KEY (message_id) REFERENCES dispute_messages(id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
CREATE TABLE IF NOT EXISTS dispute_response_state (
 complaint_id BIGINT UNSIGNED NOT NULL,
 audience VARCHAR(16) NOT NULL,
 awaiting_response TINYINT(1) NOT NULL DEFAULT 0,
 updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
 PRIMARY KEY (complaint_id,audience),
 FOREIGN KEY (complaint_id) REFERENCES complaints(id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
