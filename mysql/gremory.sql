-- TT 13 Gremory Case. Safe to apply to an existing MySQL 5.7+ TT database.
CREATE TABLE IF NOT EXISTS TT_GremoryReward (
  RewardId INT NOT NULL AUTO_INCREMENT,
  EventSerial INT NOT NULL,
  AccountID VARCHAR(10) NOT NULL,
  OwnerName VARCHAR(10) NULL,
  ItemType SMALLINT UNSIGNED NOT NULL,
  ExpiresAt DATETIME NOT NULL,
  ClaimedAt DATETIME NULL,
  ReservedFor VARCHAR(10) NULL,
  BagSlot TINYINT UNSIGNED NULL,
  BagLayout BINARY(128) NULL,
  PRIMARY KEY (RewardId), UNIQUE KEY (EventSerial),
  KEY pending_owner (AccountID,ClaimedAt,RewardId),
  UNIQUE KEY one_reservation (ReservedFor),
  FOREIGN KEY (AccountID) REFERENCES MEMB_INFO(memb___id) ON UPDATE CASCADE ON DELETE CASCADE,
  FOREIGN KEY (OwnerName) REFERENCES `Character`(Name) ON UPDATE CASCADE ON DELETE CASCADE,
  FOREIGN KEY (ReservedFor) REFERENCES `Character`(Name) ON UPDATE CASCADE ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

DELIMITER $$
DROP PROCEDURE IF EXISTS TT_GremoryReserve$$
CREATE PROCEDURE TT_GremoryReserve(p_account VARCHAR(10),p_name VARCHAR(10),p_id INT,p_slot INT,p_layout BINARY(128))
SQL SECURITY INVOKER
main: BEGIN
  DECLARE locked_name VARCHAR(10) DEFAULT NULL;
  DECLARE already INT DEFAULT NULL;
  DECLARE target INT DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  SELECT Name INTO locked_name FROM `Character` WHERE AccountID=p_account AND Name=p_name FOR UPDATE;
  IF locked_name IS NULL OR p_slot < 12 OR p_slot >= 76 THEN
    ROLLBACK; SELECT 2 AS StatusCode; LEAVE main;
  END IF;
  UPDATE TT_GremoryReward SET ReservedFor=NULL,BagSlot=NULL,BagLayout=NULL
    WHERE ReservedFor=p_name AND ExpiresAt<=UTC_TIMESTAMP();
  SELECT RewardId INTO already FROM TT_GremoryReward WHERE ReservedFor=p_name FOR UPDATE;
  IF already IS NOT NULL AND already<>p_id THEN
    COMMIT; SELECT 3 AS StatusCode; LEAVE main;
  END IF;
  SELECT RewardId INTO target FROM TT_GremoryReward WHERE RewardId=p_id AND AccountID=p_account
    AND (OwnerName IS NULL OR OwnerName=p_name) AND (ReservedFor IS NULL OR ReservedFor=p_name)
    AND ClaimedAt IS NULL AND ExpiresAt>UTC_TIMESTAMP()
    AND EXISTS (SELECT 1 FROM TT_LegacyAvailable K WHERE K.LegacyId=p_id) FOR UPDATE;
  IF target IS NULL THEN COMMIT; SELECT 2 AS StatusCode; LEAVE main; END IF;
  UPDATE TT_GremoryReward SET ReservedFor=p_name,BagSlot=p_slot,BagLayout=p_layout WHERE RewardId=target;
  COMMIT;
  SELECT 0 AS StatusCode;
END$$

-- Runs on the explicit character-selection request before GS loads inventory.
-- A changed footprint releases the reservation without touching the asset.
DROP PROCEDURE IF EXISTS TT_GremoryDeliver$$
CREATE PROCEDURE TT_GremoryDeliver(p_account VARCHAR(10),p_name VARCHAR(10))
SQL SECURITY INVOKER
main: BEGIN
  DECLARE bag VARBINARY(3776);
  DECLARE version_number INT DEFAULT NULL;
  DECLARE reward_id,slot_index,item_id,serial_number INT DEFAULT NULL;
  DECLARE expires DATETIME;
  DECLARE expected BINARY(128);
  DECLARE pos INT DEFAULT 0;
  DECLARE off16,kind,wanted INT;
  DECLARE record_bytes BINARY(16);
  DECLARE valid_slot BOOLEAN DEFAULT TRUE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  IF NOT EXISTS(SELECT 1 FROM TT_GremoryReward WHERE ReservedFor=p_name AND AccountID=p_account) THEN
    LEAVE main;
  END IF;
  START TRANSACTION;
  SELECT Inventory,DbVersion INTO bag,version_number FROM `Character`
    WHERE AccountID=p_account AND Name=p_name FOR UPDATE;
  SELECT RewardId,BagSlot,BagLayout,ItemType,ExpiresAt INTO reward_id,slot_index,expected,item_id,expires
    FROM TT_GremoryReward WHERE ReservedFor=p_name AND AccountID=p_account
    AND (OwnerName IS NULL OR OwnerName=p_name) AND ClaimedAt IS NULL
    AND EXISTS (SELECT 1 FROM TT_LegacyAvailable K WHERE K.LegacyId=TT_GremoryReward.RewardId) FOR UPDATE;
  IF reward_id IS NULL THEN COMMIT; LEAVE main; END IF;
  IF version_number IS NULL OR version_number<3 OR bag IS NULL OR OCTET_LENGTH(bag)<>3776
     OR expires<=UTC_TIMESTAMP() OR slot_index NOT BETWEEN 12 AND 75 OR expected IS NULL THEN
    SET valid_slot=FALSE;
  END IF;
  WHILE valid_slot AND pos<64 DO
    SET off16=(12+pos)*16+1;
    SET record_bytes=SUBSTRING(bag,off16,16);
    IF record_bytes=UNHEX(REPEAT('FF',16)) THEN SET kind=65535;
    ELSE SET kind=ORD(SUBSTRING(record_bytes,1,1)) + 2*(ORD(SUBSTRING(record_bytes,8,1)) & 128)
                 + 32*(ORD(SUBSTRING(record_bytes,10,1)) & 240);
    END IF;
    SET wanted=ORD(SUBSTRING(expected,2*pos+1,1))+256*ORD(SUBSTRING(expected,2*pos+2,1));
    IF kind<>wanted OR (12+pos=slot_index AND kind<>65535) THEN SET valid_slot=FALSE; END IF;
    SET pos=pos+1;
  END WHILE;
  IF NOT valid_slot THEN
    UPDATE TT_GremoryReward SET ReservedFor=NULL,BagSlot=NULL,BagLayout=NULL WHERE RewardId=reward_id;
    COMMIT; LEAVE main;
  END IF;
  -- Same counter as WZ_GetItemSerial, allocated in the same InnoDB transaction.
  UPDATE GameServerInfo SET ItemCount=ItemCount+1 WHERE Number=0;
  IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Gremory item sequence unavailable'; END IF;
  SELECT ItemCount INTO serial_number FROM GameServerInfo WHERE Number=0;
  -- Standard one-cell jewel in the TT 16-byte item format, durability 1.
  SET record_bytes=CONCAT(CHAR(item_id & 255,0,1 USING binary), UNHEX(LPAD(HEX(serial_number),8,'0')),
    CHAR((item_id & 256) >> 1,0,(item_id & 7680) >> 5,0,0,0,0,0,0 USING binary));
  UPDATE `Character` SET Inventory=INSERT(bag,slot_index*16+1,16,record_bytes)
    WHERE AccountID=p_account AND Name=p_name;
  UPDATE TT_GremoryReward SET ClaimedAt=UTC_TIMESTAMP(),ReservedFor=NULL,BagSlot=NULL,BagLayout=NULL WHERE RewardId=reward_id;
  DELETE T FROM Titan_Rewards T JOIN TT_RewardKey K ON K.TitanId=T.ID WHERE K.LegacyId=reward_id;
  IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Legacy reward no longer pending'; END IF;
  COMMIT;
END$$
DELIMITER ;

-- Online saves carry a new session key on character selection and a strictly
-- increasing sequence. Both DataServer connections consult the same InnoDB row.
CREATE TABLE IF NOT EXISTS TT_GremorySession (
  Name VARCHAR(10) NOT NULL PRIMARY KEY,
  SessionKey BINARY(16) NOT NULL,
  LastSave INT NOT NULL DEFAULT 0,
  LastFullSave INT NOT NULL DEFAULT 0,
  FOREIGN KEY (Name) REFERENCES `Character`(Name) ON UPDATE CASCADE ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TABLE IF NOT EXISTS TT_GremoryReceipt (
  RewardId INT NOT NULL PRIMARY KEY,
  Name VARCHAR(10) NOT NULL,
  SessionKey BINARY(16) NOT NULL,
  BagSlot TINYINT UNSIGNED NOT NULL,
  ItemSerial INT NOT NULL,
  Attempt INT NOT NULL,
  FOREIGN KEY (RewardId) REFERENCES TT_GremoryReward(RewardId) ON DELETE CASCADE,
  FOREIGN KEY (Name) REFERENCES `Character`(Name) ON UPDATE CASCADE ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

DELIMITER $$
DROP PROCEDURE IF EXISTS TT_GremorySave$$
CREATE PROCEDURE TT_GremorySave(p_name VARCHAR(10),p_account VARCHAR(10),p_key BINARY(16),p_seq INT,p_full BOOLEAN,
  p_reward INT,p_attempt INT,p_slot INT,p_end INT,p_bag VARBINARY(3776))
SQL SECURITY INVOKER
main: BEGIN
  -- Caller owns the transaction. Stats, inventory, receipt and save sequence
  -- commit together, including when a disconnect or a regular save wins the race.
  DECLARE recipient VARCHAR(10);
  DECLARE active_key,before_record,gem BINARY(16);
  DECLARE last_seq,last_full,kind,serial_number,receipt_slot,original_attempt INT DEFAULT NULL;
  DECLARE locked_reward INT DEFAULT NULL;
  DECLARE result_code INT DEFAULT 2;
  SELECT Name INTO recipient FROM `Character` WHERE Name=p_name AND AccountID=p_account FOR UPDATE;
  IF recipient IS NOT NULL THEN
    SELECT SessionKey,LastSave,LastFullSave INTO active_key,last_seq,last_full FROM TT_GremorySession WHERE Name=p_name FOR UPDATE;
  END IF;
  IF active_key IS NULL OR active_key<>p_key OR p_seq<=0 OR OCTET_LENGTH(p_bag)<>3776 THEN
    SELECT 0 AS Accepted,2 AS StatusCode,0 AS ItemType,0 AS ItemSerial; LEAVE main;
  END IF;
  IF p_reward>0 THEN
    -- Serialize competing characters before probing the initially absent receipt.
    SELECT RewardId INTO locked_reward FROM TT_GremoryReward WHERE RewardId=p_reward FOR UPDATE;
    SELECT R.ItemType,T.ItemSerial,T.BagSlot,T.Attempt INTO kind,serial_number,receipt_slot,original_attempt FROM TT_GremoryReceipt T
      JOIN TT_GremoryReward R ON R.RewardId=T.RewardId WHERE T.RewardId=p_reward AND T.Name=p_name AND T.SessionKey=p_key FOR UPDATE;
    IF serial_number IS NOT NULL AND receipt_slot=p_slot AND original_attempt=p_attempt THEN SET result_code=0; END IF;
  END IF;
  IF p_seq<=last_seq THEN
    IF p_full AND p_seq>last_full THEN
      UPDATE TT_GremorySession SET LastFullSave=p_seq WHERE Name=p_name;
      SELECT 1 AS Accepted,result_code AS StatusCode,kind AS ItemType,serial_number AS ItemSerial;
    ELSE SELECT 0 AS Accepted,result_code AS StatusCode,kind AS ItemType,serial_number AS ItemSerial;
    END IF;
    LEAVE main;
  END IF;
  IF p_reward>0 AND p_attempt>0 AND p_attempt<=p_seq AND p_slot>=12 AND p_slot<p_end AND p_end IN (76,108,140,172,204) THEN
    SET before_record=SUBSTRING(p_bag,p_slot*16+1,16);
    IF serial_number IS NULL AND before_record=UNHEX(REPEAT('FF',16)) THEN
      SELECT ItemType INTO kind FROM TT_GremoryReward WHERE RewardId=p_reward AND AccountID=p_account
        AND (OwnerName IS NULL OR OwnerName=p_name) AND (ReservedFor IS NULL OR ReservedFor=p_name)
        AND ClaimedAt IS NULL AND ExpiresAt>UTC_TIMESTAMP()
        AND EXISTS (SELECT 1 FROM TT_LegacyAvailable K WHERE K.LegacyId=p_reward) FOR UPDATE;
      IF kind IN (7181,7182,6159,7184) THEN
        UPDATE GameServerInfo SET ItemCount=ItemCount+1 WHERE Number=0;
        IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Gremory item sequence unavailable'; END IF;
        SELECT ItemCount INTO serial_number FROM GameServerInfo WHERE Number=0;
        INSERT INTO TT_GremoryReceipt (RewardId,Name,SessionKey,BagSlot,ItemSerial,Attempt) VALUES (p_reward,p_name,p_key,p_slot,serial_number,p_attempt);
        UPDATE TT_GremoryReward SET ClaimedAt=UTC_TIMESTAMP(),ReservedFor=NULL,BagSlot=NULL,BagLayout=NULL WHERE RewardId=p_reward;
        DELETE T FROM Titan_Rewards T JOIN TT_RewardKey K ON K.TitanId=T.ID WHERE K.LegacyId=p_reward;
        IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Legacy reward no longer pending'; END IF;
        SET result_code=0;
      END IF;
    ELSEIF serial_number IS NULL THEN SET result_code=4;
    END IF;
    IF result_code=0 THEN
      SET gem=CONCAT(CHAR(kind & 255,0,1 USING binary),UNHEX(LPAD(HEX(serial_number),8,'0')),
        CHAR((kind & 256) >> 1,0,(kind & 7680) >> 5,0,0,0,0,0,0 USING binary));
      IF before_record<>gem AND before_record<>UNHEX(REPEAT('FF',16)) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Gremory reserved cell conflicts with snapshot';
      END IF;
      SET p_bag=INSERT(p_bag,p_slot*16+1,16,gem);
    END IF;
  ELSEIF p_reward>0 THEN SET result_code=4;
  END IF;
  UPDATE `Character` SET Inventory=p_bag WHERE Name=p_name;
  UPDATE TT_GremorySession SET LastSave=p_seq,LastFullSave=IF(p_full,p_seq,LastFullSave) WHERE Name=p_name;
  SELECT 1 AS Accepted,result_code AS StatusCode,kind AS ItemType,serial_number AS ItemSerial;
END$$
DELIMITER ;
