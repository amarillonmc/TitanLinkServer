-- Titan_Rewards is the pending queue. The mapping persists after consumption,
-- so a public 32-bit claim ID need not truncate an editor's BIGINT ID.
CREATE TABLE IF NOT EXISTS TT_RewardKey (
  RewardId INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  TitanId BIGINT NULL UNIQUE,
  LegacyId INT NULL UNIQUE, EventSerial INT NULL UNIQUE
) ENGINE=InnoDB;
CREATE TABLE IF NOT EXISTS TT_RewardReceipt (
  RewardId INT NOT NULL PRIMARY KEY,
  Name VARCHAR(10) NOT NULL, SessionKey BINARY(16) NOT NULL, Attempt INT NOT NULL,
  BagSlot TINYINT UNSIGNED NOT NULL, ItemType INT NOT NULL, ItemSerial BIGINT UNSIGNED NOT NULL,
  ItemBytes BINARY(16) NOT NULL, ZenAdded INT NOT NULL, VipAdded INT NOT NULL,
  FOREIGN KEY (RewardId) REFERENCES TT_RewardKey(RewardId),
  FOREIGN KEY (Name) REFERENCES `Character`(Name) ON UPDATE CASCADE ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TABLE IF NOT EXISTS TT_RewardWallet (
  Name VARCHAR(10) NOT NULL PRIMARY KEY, SessionKey BINARY(16) NOT NULL,
  LastZen INT NOT NULL DEFAULT 0, LastVip INT NOT NULL DEFAULT 0, LastExtra INT NOT NULL DEFAULT 0,
  VipMirror INT NOT NULL,
  FOREIGN KEY (Name) REFERENCES `Character`(Name) ON UPDATE CASCADE ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
CREATE TABLE IF NOT EXISTS TT_RewardAccountFence (
  AccountID VARCHAR(10) PRIMARY KEY,
  FOREIGN KEY (AccountID) REFERENCES MEMB_INFO(memb___id) ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

DELIMITER $$
DROP PROCEDURE IF EXISTS TT_InstallRewardIndex$$
CREATE PROCEDURE TT_InstallRewardIndex()
BEGIN
  IF NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema=DATABASE()
      AND table_name='TT_RewardKey' AND column_name='EventSerial') THEN
    ALTER TABLE TT_RewardKey ADD COLUMN EventSerial INT NULL UNIQUE;
  END IF;
  IF NOT EXISTS(SELECT 1 FROM information_schema.statistics WHERE table_schema=DATABASE()
      AND table_name='Titan_Rewards' AND index_name='TT_reward_account_id') THEN
    ALTER TABLE Titan_Rewards ADD INDEX TT_reward_account_id(AccountID,ID);
  END IF;
END$$
CALL TT_InstallRewardIndex()$$
DROP PROCEDURE TT_InstallRewardIndex$$
UPDATE TT_RewardKey K JOIN TT_GremoryReward G ON G.RewardId=K.LegacyId
  SET K.EventSerial=G.EventSerial WHERE K.EventSerial IS NULL$$
-- InnoDB 5.7 rebuilds AUTO_INCREMENT from MAX(ID) after a restart. Both
-- source tables can become empty. Preserve old receipts without reassigning
-- their public IDs to a newly inserted row with the same physical number.
DROP TRIGGER IF EXISTS TT_NewTitanRewardIdentity$$
CREATE TRIGGER TT_NewTitanRewardIdentity AFTER INSERT ON Titan_Rewards FOR EACH ROW
  UPDATE TT_RewardKey SET TitanId=NULL WHERE TitanId=NEW.ID$$
DROP TRIGGER IF EXISTS TT_NewLegacyRewardIdentity$$
CREATE TRIGGER TT_NewLegacyRewardIdentity AFTER INSERT ON TT_GremoryReward FOR EACH ROW
  UPDATE TT_RewardKey SET LegacyId=NULL WHERE LegacyId=NEW.RewardId$$
-- The caller holds a transaction. Historical claimed records get a key only.
DROP PROCEDURE IF EXISTS TT_MaterializeAward$$
CREATE PROCEDURE TT_MaterializeAward(p_old INT)
SQL SECURITY INVOKER
main: BEGIN
  DECLARE owner_id,role_name VARCHAR(10);
  DECLARE kind,known,event_serial INT DEFAULT NULL;
  DECLARE claimed,expires DATETIME;
  SELECT AccountID,OwnerName,ItemType,ClaimedAt,ExpiresAt,EventSerial INTO owner_id,role_name,kind,claimed,expires,event_serial
    FROM TT_GremoryReward WHERE RewardId=p_old FOR UPDATE;
  IF owner_id IS NULL THEN LEAVE main; END IF;
  SELECT MAX(RewardId) INTO known FROM TT_RewardKey WHERE EventSerial=event_serial;
  IF known IS NOT NULL THEN LEAVE main; END IF;
  IF NOT EXISTS(SELECT 1 FROM TT_RewardKey WHERE RewardId=p_old) THEN
    INSERT INTO TT_RewardKey(RewardId,LegacyId,EventSerial) VALUES(p_old,p_old,event_serial);
  ELSE INSERT INTO TT_RewardKey(LegacyId,EventSerial) VALUES(p_old,event_serial); END IF;
  IF claimed IS NULL AND expires>UTC_TIMESTAMP() THEN
    INSERT INTO Titan_Rewards(AccountID,Name,Zen,VIPMoney,Num,Lvl,Opt,Luck,Skill,Dur,Excellent,Ancient,JOH,
        Sock1,Sock2,Sock3,Sock4,Sock5,Days,SerialFFFFFFFE)
    VALUES(owner_id,COALESCE(role_name,''),0,0,kind,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0);
    UPDATE TT_RewardKey SET TitanId=LAST_INSERT_ID() WHERE LegacyId=p_old;
  END IF;
END$$
DROP PROCEDURE IF EXISTS TT_MigrateAwards$$
CREATE PROCEDURE TT_MigrateAwards()
BEGIN
  DECLARE id_num INT;
  DECLARE finished BOOLEAN DEFAULT FALSE;
  DECLARE old_awards CURSOR FOR SELECT G.RewardId FROM TT_GremoryReward G LEFT JOIN TT_RewardKey K ON K.LegacyId=G.RewardId
    WHERE K.RewardId IS NULL ORDER BY G.RewardId;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET finished=TRUE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION; OPEN old_awards;
  migrate: LOOP
    FETCH old_awards INTO id_num;
    IF finished THEN LEAVE migrate; END IF;
    CALL TT_MaterializeAward(id_num);
  END LOOP;
  CLOSE old_awards; COMMIT;
END$$
CALL TT_MigrateAwards()$$
DROP PROCEDURE TT_MigrateAwards$$
DROP PROCEDURE IF EXISTS TT_IndexRewards$$
CREATE PROCEDURE TT_IndexRewards(p_account VARCHAR(10))
SQL SECURITY INVOKER
BEGIN
  DELETE T FROM Titan_Rewards T JOIN TT_RewardKey K ON K.TitanId=T.ID JOIN TT_GremoryReward G ON G.RewardId=K.LegacyId
    WHERE T.AccountID=p_account AND G.AccountID=p_account AND G.ExpiresAt<=UTC_TIMESTAMP();
  INSERT INTO TT_RewardKey(TitanId) SELECT T.ID FROM Titan_Rewards T LEFT JOIN TT_RewardKey K ON K.TitanId=T.ID
    WHERE T.AccountID=p_account AND K.RewardId IS NULL ORDER BY T.ID
    ON DUPLICATE KEY UPDATE TitanId=VALUES(TitanId);
END$$
DROP TRIGGER IF EXISTS TT_RemoveRoleRewards$$
CREATE TRIGGER TT_RemoveRoleRewards AFTER DELETE ON `Character` FOR EACH ROW
  DELETE FROM Titan_Rewards WHERE AccountID=OLD.AccountID AND Name=OLD.Name$$
DROP TRIGGER IF EXISTS TT_RemoveAccountRewards$$
CREATE TRIGGER TT_RemoveAccountRewards AFTER DELETE ON MEMB_INFO FOR EACH ROW
  DELETE FROM Titan_Rewards WHERE AccountID=OLD.memb___id$$
DELIMITER ;

CREATE OR REPLACE SQL SECURITY INVOKER VIEW TT_SharedRewards AS
SELECT K.RewardId,K.LegacyId,T.*,G.ExpiresAt,G.ReservedFor,
  CONCAT_WS(',',IF(T.Num=-1,65535,T.Num),T.Lvl,T.Opt,T.Luck,T.Skill,T.Dur,T.Excellent,T.Ancient,T.JOH,
    T.Sock1,T.Sock2,T.Sock3,T.Sock4,T.Sock5,T.Days,T.SerialFFFFFFFE,T.Zen,T.VIPMoney) AS RewardSignature
FROM TT_RewardKey K JOIN Titan_Rewards T ON T.ID=K.TitanId
LEFT JOIN TT_GremoryReward G ON G.RewardId=K.LegacyId;
-- Older game servers know a fixed one-cell jewel without wallet credits.
-- If an editor changes its pending payload, only a full-spec claim can issue it.
CREATE OR REPLACE SQL SECURITY INVOKER VIEW TT_LegacyAvailable AS
SELECT V.LegacyId FROM TT_SharedRewards V JOIN TT_GremoryReward G ON G.RewardId=V.LegacyId
WHERE V.AccountID=G.AccountID AND V.Name=COALESCE(G.OwnerName,'')
  AND V.RewardSignature=CONCAT(G.ItemType,',0,0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0');

DELIMITER $$
DROP PROCEDURE IF EXISTS TT_SharedSave$$
CREATE PROCEDURE TT_SharedSave(p_name VARCHAR(10),p_account VARCHAR(10),p_key BINARY(16),p_seq INT,p_full BOOLEAN,
  p_reward INT,p_attempt INT,p_slot INT,p_end INT,p_w INT,p_h INT,p_signature VARCHAR(180),p_template BINARY(16),
  p_zen BIGINT,p_vip BIGINT,p_vip_base BIGINT,p_bag VARBINARY(3776))
SQL SECURITY INVOKER
main: BEGIN
  DECLARE active_key,gem,cell BINARY(16);
  DECLARE recipient VARCHAR(10);
  DECLARE row_id,serial_no,actual_zen,actual_vip,mirror_vip,base_zen,base_vip BIGINT;
  DECLARE last_seq,last_full,last_zen,last_vip,legacy,kind,item_days,special,reward_zen,reward_vip INT;
  DECLARE result_code INT DEFAULT 2;
  DECLARE accepted,inserted,match_receipt BOOL DEFAULT FALSE;
  DECLARE x,y INT DEFAULT 0;
  DECLARE signature_in_db VARCHAR(180);
  SELECT Name,Money INTO recipient,actual_zen FROM `Character` WHERE Name=p_name AND AccountID=p_account FOR UPDATE;
  SELECT SessionKey,LastSave,LastFullSave INTO active_key,last_seq,last_full FROM TT_GremorySession WHERE Name=p_name FOR UPDATE;
  IF recipient IS NULL OR active_key IS NULL OR active_key<>p_key OR p_seq<=0 OR OCTET_LENGTH(p_bag)<>3776 THEN
    SELECT 0 AS Accepted,2 AS StatusCode,0 AS ItemType,0 AS ItemSerial,0 AS ZenAdded,0 AS VipAdded,'' AS Gem; LEAVE main;
  END IF;
  SELECT LastZen,LastVip,VipMirror INTO last_zen,last_vip,mirror_vip FROM TT_RewardWallet
    WHERE Name=p_name AND SessionKey=p_key FOR UPDATE;
  IF last_zen IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='No shared reward wallet session'; END IF;
  IF last_vip=0 THEN SET mirror_vip=p_vip_base; END IF;
  IF p_reward>0 THEN
    SELECT TitanId,LegacyId INTO row_id,legacy FROM TT_RewardKey WHERE RewardId=p_reward FOR UPDATE;
    SELECT ItemType,ItemSerial,ItemBytes,ZenAdded,VipAdded INTO kind,serial_no,gem,reward_zen,reward_vip
      FROM TT_RewardReceipt WHERE RewardId=p_reward AND Name=p_name AND SessionKey=p_key AND Attempt=p_attempt AND BagSlot=p_slot FOR UPDATE;
    IF kind IS NOT NULL THEN SET match_receipt=TRUE; SET result_code=0; END IF;
  END IF;
  -- Before its ACK the GS still has the uncredited balances. Only the exact
  -- in-flight attempt may project the credit into a subsequent snapshot.
  SET base_zen=IF(p_seq>last_zen,p_zen,actual_zen);
  IF NOT match_receipt AND p_reward>0 AND p_attempt>0 AND p_seq>last_seq AND row_id IS NOT NULL THEN
    SELECT IF(Num=-1,65535,Num),Days,SerialFFFFFFFE,Zen,VIPMoney,RewardSignature
      INTO kind,item_days,special,reward_zen,reward_vip,signature_in_db FROM TT_SharedRewards
      WHERE RewardId=p_reward AND AccountID=p_account AND (Name=p_name OR Name='') AND (ExpiresAt IS NULL OR ExpiresAt>UTC_TIMESTAMP())
      AND (ReservedFor IS NULL OR ReservedFor=p_name) FOR UPDATE;
    IF kind IS NOT NULL THEN
      SET result_code=5;
      IF BINARY signature_in_db=BINARY p_signature AND reward_zen>=0 AND reward_vip>=0 AND item_days>=0
         AND UNIX_TIMESTAMP()+item_days*86400<=4294967295 AND special IN(0,1)
         AND ((kind BETWEEN 0 AND 8191) OR (kind=65535 AND (reward_zen>0 OR reward_vip>0))) THEN
        SET result_code=0;
        IF kind=65535 THEN
          IF p_slot<>255 OR p_w<>0 OR p_h<>0 THEN SET result_code=4; END IF;
        ELSEIF p_end NOT IN(76,108,140,172,204) OR p_w<1 OR p_w>8 OR p_h<1 OR p_slot<12
          OR MOD(p_slot-12,8)+p_w>8 OR p_slot+(p_h-1)*8+p_w>p_end THEN SET result_code=4;
        ELSE
          WHILE y<p_h DO
            SET x=0;
            WHILE x<p_w DO
              IF SUBSTRING(p_bag,16*(p_slot+8*y+x)+1,16)<>UNHEX(REPEAT('FF',16)) THEN SET result_code=4; END IF;
              SET x=x+1;
            END WHILE;
            SET y=y+1;
          END WHILE;
          IF kind<>ORD(SUBSTRING(p_template,1,1))+2*(ORD(SUBSTRING(p_template,8,1))&128)+32*(ORD(SUBSTRING(p_template,10,1))&240)
            THEN SET result_code=5; END IF;
        END IF;
        IF result_code=0 AND reward_vip>0 THEN
          IF p_vip_base NOT BETWEEN 0 AND 2147483647 OR p_vip NOT BETWEEN 0 AND 2147483647 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='No valid GS account balance baseline';
          END IF;
          SELECT SCFVipMoney INTO actual_vip FROM MEMB_INFO WHERE memb___id=p_account FOR UPDATE;
          SET base_vip=actual_vip+IF(p_seq>last_vip,p_vip-mirror_vip,0);
          IF base_vip+reward_vip>2147483647 OR base_vip<0 OR p_vip+reward_vip>2147483647 THEN SET result_code=6; END IF;
        END IF;
        IF result_code=0 AND reward_zen>0 AND (base_zen<0 OR base_zen+reward_zen>2000000000) THEN SET result_code=6; END IF;
        IF result_code=0 THEN
          SET serial_no=0; SET gem=UNHEX(REPEAT('FF',16));
          IF kind<>65535 THEN
            IF item_days>0 THEN SET serial_no=UNIX_TIMESTAMP()+item_days*86400;
            ELSEIF special<>0 THEN SET serial_no=4294967294;
            ELSE
              UPDATE GameServerInfo SET ItemCount=ItemCount+1 WHERE Number=0;
              IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='No shared reward serial'; END IF;
              SELECT ItemCount INTO serial_no FROM GameServerInfo WHERE Number=0;
            END IF;
            IF serial_no<1 OR serial_no>4294967295 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Unrepresentable reward serial'; END IF;
            SET gem=INSERT(p_template,4,4,UNHEX(LPAD(HEX(serial_no),8,'0')));
            IF item_days>0 THEN SET gem=INSERT(gem,10,1,CHAR(ORD(SUBSTRING(gem,10,1))|2 USING binary)); END IF;
          END IF;
          INSERT INTO TT_RewardReceipt VALUES(p_reward,p_name,p_key,p_attempt,p_slot,kind,serial_no,gem,reward_zen,reward_vip);
          DELETE FROM Titan_Rewards WHERE ID=row_id;
          IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Shared reward source changed'; END IF;
          IF legacy IS NOT NULL THEN UPDATE TT_GremoryReward SET ClaimedAt=UTC_TIMESTAMP(),ReservedFor=NULL,BagSlot=NULL,BagLayout=NULL WHERE RewardId=legacy; END IF;
          SET inserted=TRUE;
        END IF;
      END IF;
    END IF;
  END IF;
  IF result_code=0 AND kind<>65535 AND p_seq>last_seq THEN
    SET cell=SUBSTRING(p_bag,p_slot*16+1,16);
    IF cell<>gem AND cell<>UNHEX(REPEAT('FF',16)) THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Shared reward cell conflicts'; END IF;
    SET p_bag=INSERT(p_bag,p_slot*16+1,16,gem);
  END IF;
  IF p_seq>last_seq THEN
    UPDATE `Character` SET Inventory=p_bag WHERE Name=p_name;
    UPDATE TT_GremorySession SET LastSave=p_seq WHERE Name=p_name;
    SET accepted=TRUE;
  END IF;
  IF p_full AND p_seq>last_full THEN
    UPDATE TT_GremorySession SET LastFullSave=p_seq WHERE Name=p_name;
    SET accepted=TRUE;
  END IF;
  IF (p_full OR (result_code=0 AND reward_zen>0)) AND (p_seq>last_zen OR inserted) THEN
    SET base_zen=base_zen+IF(result_code=0,reward_zen,0);
    IF base_zen NOT BETWEEN 0 AND 2000000000 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Reward Zen snapshot out of range'; END IF;
    UPDATE `Character` SET Money=base_zen WHERE Name=p_name;
    UPDATE TT_RewardWallet SET LastZen=GREATEST(LastZen,p_seq) WHERE Name=p_name;
  END IF;
  IF result_code=0 AND reward_vip>0 AND (p_seq>last_vip OR inserted) THEN
    IF actual_vip IS NULL THEN SELECT SCFVipMoney INTO actual_vip FROM MEMB_INFO WHERE memb___id=p_account FOR UPDATE; END IF;
    SET base_vip=actual_vip+IF(p_seq>last_vip,p_vip-mirror_vip,0);
    SET base_vip=base_vip+reward_vip;
    SET mirror_vip=IF(p_seq>last_vip,p_vip,mirror_vip)+reward_vip;
    IF base_vip NOT BETWEEN 0 AND 2147483647 OR mirror_vip NOT BETWEEN 0 AND 2147483647 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Reward VIP snapshot out of range';
    END IF;
    UPDATE MEMB_INFO SET SCFVipMoney=base_vip WHERE memb___id=p_account;
    UPDATE TT_RewardWallet SET VipMirror=mirror_vip,LastVip=GREATEST(LastVip,p_seq) WHERE Name=p_name;
  END IF;
  SELECT accepted AS Accepted,result_code AS StatusCode,COALESCE(kind,65535) AS ItemType,COALESCE(serial_no,0) AS ItemSerial,
    IF(result_code=0,reward_zen,0) AS ZenAdded,IF(result_code=0,reward_vip,0) AS VipAdded,HEX(gem) AS Gem;
END$$
DROP PROCEDURE IF EXISTS TT_SharedExtra$$
CREATE PROCEDURE TT_SharedExtra(p_name VARCHAR(10),p_account VARCHAR(10),p_key BINARY(16),p_seq INT,
  p_reward INT,p_attempt INT,p_slot INT,p_snapshot BIGINT,p_vip_base BIGINT)
SQL SECURITY INVOKER
main: BEGIN
  DECLARE role_name VARCHAR(10);
  DECLARE active_key BINARY(16);
  DECLARE last_extra,last_vip,credit INT DEFAULT 0;
  DECLARE mirror_vip,actual_vip,desired BIGINT;
  SELECT Name INTO role_name FROM `Character` WHERE Name=p_name AND AccountID=p_account FOR UPDATE;
  SELECT SessionKey INTO active_key FROM TT_GremorySession WHERE Name=p_name FOR UPDATE;
  IF role_name IS NULL OR active_key IS NULL OR active_key<>p_key THEN
    SELECT 0 AS Accepted,0 AS VipMoney; LEAVE main;
  END IF;
  SELECT LastExtra,LastVip,VipMirror INTO last_extra,last_vip,mirror_vip FROM TT_RewardWallet
    WHERE Name=p_name AND SessionKey=p_key FOR UPDATE;
  IF mirror_vip IS NULL OR p_seq<=last_extra THEN SELECT 0 AS Accepted,0 AS VipMoney; LEAVE main; END IF;
  IF p_vip_base NOT BETWEEN 0 AND 2147483647 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='No valid account save baseline'; END IF;
  IF last_vip=0 THEN SET mirror_vip=p_vip_base; END IF;
  SELECT SCFVipMoney INTO actual_vip FROM MEMB_INFO WHERE memb___id=p_account FOR UPDATE;
  IF p_seq>last_vip THEN
    IF p_reward>0 THEN
      SELECT COALESCE(MAX(VipAdded),0) INTO credit FROM TT_RewardReceipt WHERE RewardId=p_reward AND
        Name=p_name AND SessionKey=p_key AND Attempt=p_attempt AND BagSlot=p_slot;
    END IF;
    SET desired=p_snapshot+credit;
    SET actual_vip=actual_vip+desired-mirror_vip;
    IF desired NOT BETWEEN 0 AND 2147483647 OR actual_vip NOT BETWEEN 0 AND 2147483647 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Account VIP snapshot out of range';
    END IF;
    UPDATE TT_RewardWallet SET LastVip=p_seq,VipMirror=desired WHERE Name=p_name;
  END IF;
  UPDATE TT_RewardWallet SET LastExtra=p_seq WHERE Name=p_name;
  SELECT 1 AS Accepted,actual_vip AS VipMoney;
END$$
DELIMITER ;
