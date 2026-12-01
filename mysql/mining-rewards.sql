-- Version 1 GS batches contain up to 256 reward lines (7214 bytes).
-- Retain the original bytes after claim or character deletion so a replay
-- can never create another set of pending rewards.
CREATE TABLE IF NOT EXISTS TT_MiningSettlement (
  BatchId BINARY(16) NOT NULL PRIMARY KEY,
  AccountID VARCHAR(10) NOT NULL, Name VARCHAR(10) NOT NULL,
  Payload VARBINARY(7214) NOT NULL,
  StatusCode TINYINT UNSIGNED NOT NULL,
  CreatedAt TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
