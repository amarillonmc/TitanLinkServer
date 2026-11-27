-- Run after schema.sql with the same database selected.
DELIMITER $$

DROP PROCEDURE IF EXISTS WZ_CreateCharacter$$
CREATE PROCEDURE WZ_CreateCharacter(IN p_account VARCHAR(10), IN p_name VARCHAR(10), IN p_class TINYINT UNSIGNED)
SQL SECURITY INVOKER
main: BEGIN
  DECLARE slot_no INT DEFAULT -1;
  DECLARE EXIT HANDLER FOR 1062
  BEGIN
    ROLLBACK;
    SELECT 0 AS Result, -1 AS Slot;
  END;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  IF NOT EXISTS (SELECT 1 FROM MEMB_INFO WHERE memb___id=p_account)
     OR NOT EXISTS (SELECT 1 FROM DefaultClassType WHERE Class=p_class) THEN
    ROLLBACK;
    SELECT 2 AS Result, -1 AS Slot;
    LEAVE main;
  END IF;
  INSERT INTO AccountCharacter (Id) VALUES (p_account) ON DUPLICATE KEY UPDATE Id=Id;
  SELECT CASE WHEN COALESCE(GameID1,'')='' THEN 0
              WHEN COALESCE(GameID2,'')='' THEN 1
              WHEN COALESCE(GameID3,'')='' THEN 2
              WHEN COALESCE(GameID4,'')='' THEN 3
              WHEN COALESCE(GameID5,'')='' THEN 4 ELSE -1 END
    INTO slot_no FROM AccountCharacter WHERE Id=p_account FOR UPDATE;
  IF slot_no<0 THEN
    ROLLBACK;
    SELECT 3 AS Result, -1 AS Slot;
    LEAVE main;
  END IF;
  IF EXISTS (SELECT 1 FROM BotPet WHERE Name=p_name) THEN
    ROLLBACK;
    SELECT 0 AS Result, -1 AS Slot;
    LEAVE main;
  END IF;
  INSERT INTO `Character` (AccountID, Name, cLevel, LevelUpPoint, Class, Strength, Dexterity, Vitality, Energy,
      Inventory, MagicList, Life, MaxLife, Mana, MaxMana, MapNumber, MapPosX, MapPosY, MDate, LDate, Quest, DbVersion, Leadership, Money)
    SELECT p_account, p_name, `Level`, LevelUpPoint, Class, Strength, Dexterity, Vitality, Energy,
      Inventory, MagicList, Life, MaxLife, Mana, MaxMana, MapNumber, MapPosX, MapPosY, NOW(), NOW(), Quest, DbVersion, Leadership, 0
    FROM DefaultClassType WHERE Class=p_class;
  UPDATE AccountCharacter SET GameID1=IF(slot_no=0,p_name,GameID1), GameID2=IF(slot_no=1,p_name,GameID2),
      GameID3=IF(slot_no=2,p_name,GameID3), GameID4=IF(slot_no=3,p_name,GameID4), GameID5=IF(slot_no=4,p_name,GameID5)
    WHERE Id=p_account;
  INSERT INTO SCFS5Quest (AccountID, Name, SCFS5Quest) VALUES (p_account, p_name, 0x00);
  COMMIT;
  SELECT 1 AS Result, slot_no AS Slot;
END$$

DROP PROCEDURE IF EXISTS WZ_CONNECT_MEMB$$
CREATE PROCEDURE WZ_CONNECT_MEMB(IN p_account VARCHAR(10), IN p_server VARCHAR(64), IN p_ip VARCHAR(45))
SQL SECURITY INVOKER
BEGIN
  INSERT INTO MEMB_STAT (memb___id, ConnectStat, ServerName, IP, ConnectTM)
    VALUES (p_account, 1, LEFT(p_server,10), LEFT(p_ip,15), NOW())
    ON DUPLICATE KEY UPDATE ConnectStat=1, ServerName=VALUES(ServerName), IP=VALUES(IP), ConnectTM=VALUES(ConnectTM);
END$$

DROP PROCEDURE IF EXISTS WZ_DISCONNECT_MEMB$$
CREATE PROCEDURE WZ_DISCONNECT_MEMB(IN p_account VARCHAR(10))
SQL SECURITY INVOKER
BEGIN
  UPDATE MEMB_STAT SET ConnectStat=0, DisConnectTM=NOW() WHERE memb___id=p_account;
END$$

DROP PROCEDURE IF EXISTS WZ_GetItemSerial$$
CREATE PROCEDURE WZ_GetItemSerial()
SQL SECURITY INVOKER
BEGIN
  UPDATE GameServerInfo SET ItemCount=LAST_INSERT_ID(ItemCount+1) WHERE Number=0;
  IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Missing GameServerInfo sequence'; END IF;
  SELECT LAST_INSERT_ID() AS ItemSerial;
END$$

DROP PROCEDURE IF EXISTS TT_GetMuShopItemSerial$$
CREATE PROCEDURE TT_GetMuShopItemSerial()
SQL SECURITY INVOKER
BEGIN
  UPDATE GameServerInfo SET MuShopItemCount=LAST_INSERT_ID(MuShopItemCount+1) WHERE Number=0;
  IF ROW_COUNT()<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Missing GameServerInfo sequence'; END IF;
  SELECT LAST_INSERT_ID() AS ItemSerial;
END$$

DROP PROCEDURE IF EXISTS WZ_UserGuidCreate$$
CREATE PROCEDURE WZ_UserGuidCreate(IN p_name VARCHAR(10))
SQL SECURITY INVOKER
BEGIN
  DECLARE user_guid INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  INSERT INTO T_CGuid (Name) VALUES (p_name) ON DUPLICATE KEY UPDATE GUID=LAST_INSERT_ID(GUID);
  SET user_guid=LAST_INSERT_ID();
  INSERT INTO T_FriendMain (GUID, Name, FriendCount, MemoCount) VALUES (user_guid,p_name,1,10)
    ON DUPLICATE KEY UPDATE GUID=GUID;
  COMMIT;
  SELECT 0 AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_CW_InfoLoad$$
CREATE PROCEDURE WZ_CW_InfoLoad(IN p_group INT)
SQL SECURITY INVOKER
BEGIN
  INSERT INTO MuCrywolf_DATA (MAP_SVR_GROUP) VALUES (p_group)
    ON DUPLICATE KEY UPDATE MAP_SVR_GROUP=MAP_SVR_GROUP;
  SELECT CRYWOLF_OCCUFY, CRYWOLF_STATE FROM MuCrywolf_DATA WHERE MAP_SVR_GROUP=p_group;
END$$
DELIMITER ;

