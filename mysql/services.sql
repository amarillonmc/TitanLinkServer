-- TT ranking, friends, guild, mail and event procedures for a single MySQL schema.
DELIMITER $$

DROP PROCEDURE IF EXISTS TT_DGScore$$
CREATE PROCEDURE TT_DGScore(p_server INT, p_account VARCHAR(10), p_name VARCHAR(10), p_won INT, p_passed INT, p_total INT)
INSERT INTO DOPPELGANGER_INFO (ServerCode, Account, Name, Win, Lost, MobPassed, MobToPass)
VALUES (p_server, p_account, p_name, p_won=1, p_won<>1, p_passed, p_total)
ON DUPLICATE KEY UPDATE Win=Win+(p_won=1), Lost=Lost+(p_won<>1),
    MobPassed=MobPassed+p_passed, MobToPass=MobToPass+p_total$$

DROP PROCEDURE IF EXISTS TT_DuelScore$$
CREATE PROCEDURE TT_DuelScore(p_server INT, p_account VARCHAR(10), p_name VARCHAR(10), p_won INT, p_average INT)
INSERT INTO DUEL_INFO (ServerCode, Account, Name, Win, Lost, Average)
VALUES (p_server, p_account, p_name, p_won=1, p_won<>1, p_average)
ON DUPLICATE KEY UPDATE Win=Win+(p_won=1), Lost=Lost+(p_won<>1), Average=Average+p_average$$

DROP PROCEDURE IF EXISTS TT_IGScore$$
CREATE PROCEDURE TT_IGScore(p_server INT, p_account VARCHAR(10), p_name VARCHAR(10), p_day INT)
INSERT INTO IMPERIALGUARDIAN_INFO (ServerCode, Account, Name, PlayDay, WinCount)
VALUES (p_server, p_account, p_name, p_day, 1) ON DUPLICATE KEY UPDATE WinCount=WinCount+1$$

DROP PROCEDURE IF EXISTS TT_MonstersKilledScore$$
CREATE PROCEDURE TT_MonstersKilledScore(p_server INT, p_account VARCHAR(10), p_name VARCHAR(10), p_monster INT)
INSERT INTO MONSTERSKILLED_INFO (ServerCode, Account, Name, Monster, KillCount)
VALUES (p_server, p_account, p_name, p_monster, 1) ON DUPLICATE KEY UPDATE KillCount=KillCount+1$$

DROP PROCEDURE IF EXISTS SP_POINT_ACCUMULATION$$
CREATE PROCEDURE SP_POINT_ACCUMULATION(p_server INT, p_square INT, p_account VARCHAR(10), p_name VARCHAR(10), p_class INT, p_points INT)
INSERT INTO EVENT_INFO (Server,Square,AccountID,CharacterName,Class,Point)
VALUES (p_server,p_square,p_account,p_name,p_class,p_points)
ON DUPLICATE KEY UPDATE Square=p_square, Point=Point+p_points$$

DROP PROCEDURE IF EXISTS SP_LEFT_ENTERCOUNT_BC$$
CREATE PROCEDURE SP_LEFT_ENTERCOUNT_BC(p_account VARCHAR(10), p_name VARCHAR(10), p_server INT)
BEGIN
    INSERT INTO T_ENTER_CHECK_BC (AccountID,CharName,ServerCode) VALUES (p_account,p_name,p_server)
        ON DUPLICATE KEY UPDATE CharName=VALUES(CharName);
    SELECT 6 - CAST(ToDayEnterCount AS SIGNED) AS LeftEnterCount FROM T_ENTER_CHECK_BC
        WHERE AccountID=p_account AND CharName=p_name AND ServerCode=p_server;
END$$

DROP PROCEDURE IF EXISTS SP_POINT_ACCM_BC_5TH$$
CREATE PROCEDURE SP_POINT_ACCM_BC_5TH(p_server INT, p_bridge INT, p_account VARCHAR(10), p_name VARCHAR(10), p_class INT, p_points INT, p_time INT, p_alive INT)
INSERT INTO EVENT_INFO_BC_5TH
    (Server,Bridge,AccountID,CharacterName,Class,Point,PlayCount,SumLeftTime,MinLeftTime,RegDate,AlivePartyCount,MaxPointLeftTime)
VALUES (p_server,p_bridge,p_account,p_name,p_class,GREATEST(0,p_points),1,IF(p_points<0,0,p_time),
    IF(p_points<0,0,p_time),CURRENT_DATE,IF(p_points<0,0,p_alive),IF(p_points<0,0,p_time))
ON DUPLICATE KEY UPDATE
    MaxPointLeftTime=CASE WHEN p_points>Point AND p_points>0 THEN p_time
                         WHEN p_points=Point AND p_points>0 THEN GREATEST(p_time,MaxPointLeftTime)
                         ELSE MaxPointLeftTime END,
    MinLeftTime=IF(p_alive>=AlivePartyCount AND p_points>0,GREATEST(MinLeftTime,p_time),MinLeftTime),
    AlivePartyCount=GREATEST(AlivePartyCount,p_alive), Point=GREATEST(0,Point,p_points),
    PlayCount=PlayCount+1, SumLeftTime=SumLeftTime+p_time, Bridge=p_bridge$$

DROP PROCEDURE IF EXISTS SCF_GENSRANKINGUPDATE$$
CREATE PROCEDURE SCF_GENSRANKINGUPDATE(p_family INT)
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN DROP TEMPORARY TABLE IF EXISTS tt_gens_order; RESIGNAL; END;
    CREATE TEMPORARY TABLE tt_gens_order (PositionID INT AUTO_INCREMENT PRIMARY KEY, Name VARCHAR(10) UNIQUE);
    INSERT INTO tt_gens_order (Name) SELECT Name FROM `Character` WHERE SCFGensFamily=p_family
        ORDER BY SCFGensContribution DESC, Name;
    UPDATE `Character` c JOIN tt_gens_order r ON r.Name=c.Name SET c.SCFGensRank=r.PositionID;
    DROP TEMPORARY TABLE tt_gens_order;
END$$

DROP PROCEDURE IF EXISTS WZ_GuildCreate$$
CREATE PROCEDURE WZ_GuildCreate(p_guild VARCHAR(8), p_master VARCHAR(10))
BEGIN
    DECLARE v_step INT DEFAULT 1;
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT v_step AS Result; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    INSERT INTO Guild (G_Name,G_Master) VALUES (p_guild,p_master);
    SET v_step=2;
    INSERT INTO GuildMember (Name,G_Name,G_Level) VALUES (p_master,p_guild,1);
    COMMIT;
    SELECT 0 AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_SetGuildDelete$$
CREATE PROCEDURE WZ_SetGuildDelete(p_guild VARCHAR(8))
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    DELETE FROM GuildMember WHERE G_Name=p_guild;
    DELETE FROM Guild WHERE G_Name=p_guild;
    COMMIT;
    SELECT 1 AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_WaitFriendAdd$$
CREATE PROCEDURE WZ_WaitFriendAdd(p_name VARCHAR(10), p_friend VARCHAR(10))
BEGIN
    DECLARE v_owner, v_friend, v_result INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT 7 AS Result; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID INTO v_owner FROM T_FriendMain WHERE Name=p_name FOR UPDATE;
    SELECT GUID INTO v_friend FROM T_FriendMain WHERE Name=p_friend FOR UPDATE;
    IF v_owner IS NULL THEN SET v_result=3;
    ELSEIF v_friend IS NULL THEN SET v_result=5;
    ELSEIF COALESCE((SELECT cLevel FROM `Character` WHERE Name=p_friend),0)<6 THEN SET v_result=6;
    ELSE
        INSERT INTO T_FriendList (GUID,FriendGuid,FriendName) VALUES (v_owner,v_friend,p_friend);
        IF EXISTS (SELECT 1 FROM T_FriendList WHERE GUID=v_friend AND FriendGuid=v_owner) THEN
            UPDATE T_FriendList SET Del=0 WHERE GUID=v_friend AND FriendGuid=v_owner;
            SET v_result=8;
        ELSE
            INSERT INTO T_WaitFriend (GUID,FriendGuid,FriendName) VALUES (v_friend,v_owner,p_name);
            SET v_result=0;
        END IF;
    END IF;
    COMMIT;
    SELECT v_result AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_FriendAdd$$
CREATE PROCEDURE WZ_FriendAdd(p_name VARCHAR(10), p_friend VARCHAR(10))
BEGIN
    DECLARE v_owner, v_friend, v_result INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT 2 AS Result; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID INTO v_owner FROM T_FriendMain WHERE Name=p_name FOR UPDATE;
    SELECT GUID INTO v_friend FROM T_FriendMain WHERE Name=p_friend FOR UPDATE;
    IF v_friend IS NULL THEN SET v_result=5;
    ELSEIF v_owner IS NULL THEN SET v_result=3;
    ELSE
        INSERT INTO T_FriendList (GUID,FriendGuid,FriendName) VALUES (v_owner,v_friend,p_friend);
        DELETE FROM T_WaitFriend WHERE GUID=v_owner AND FriendGuid=v_friend;
        SET v_result=1;
    END IF;
    COMMIT;
    SELECT v_result AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_FriendDel$$
CREATE PROCEDURE WZ_FriendDel(p_name VARCHAR(10), p_friend VARCHAR(10))
BEGIN
    DECLARE v_owner, v_friend, v_result INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID INTO v_owner FROM T_FriendMain WHERE Name=p_name FOR UPDATE;
    SELECT GUID INTO v_friend FROM T_FriendMain WHERE Name=p_friend FOR UPDATE;
    IF v_owner IS NULL THEN SET v_result=3;
    ELSEIF v_friend IS NULL THEN SET v_result=5;
    ELSE
        DELETE FROM T_FriendList WHERE GUID=v_owner AND FriendGuid=v_friend;
        IF ROW_COUNT()=0 THEN SET v_result=2;
        ELSE
            UPDATE T_FriendList SET Del=1 WHERE GUID=v_friend AND FriendGuid=v_owner;
            SET v_result=1;
        END IF;
    END IF;
    COMMIT;
    SELECT v_result AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_WaitFriendDel$$
CREATE PROCEDURE WZ_WaitFriendDel(p_name VARCHAR(10), p_friend VARCHAR(10))
BEGIN
    DECLARE v_owner, v_friend, v_result INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID INTO v_owner FROM T_FriendMain WHERE Name=p_name FOR UPDATE;
    SELECT GUID INTO v_friend FROM T_FriendMain WHERE Name=p_friend FOR UPDATE;
    IF v_owner IS NULL THEN SET v_result=3;
    ELSEIF v_friend IS NULL THEN SET v_result=5;
    ELSE
        DELETE FROM T_WaitFriend WHERE GUID=v_owner AND FriendGuid=v_friend;
        IF ROW_COUNT()=0 THEN SET v_result=2;
        ELSE
            UPDATE T_FriendList SET Del=1 WHERE GUID=v_friend AND FriendGuid=v_owner;
            SET v_result=0;
        END IF;
    END IF;
    COMMIT;
    SELECT v_result AS Result;
END$$

DROP PROCEDURE IF EXISTS WZ_WriteMail$$
CREATE PROCEDURE WZ_WriteMail(p_sender VARCHAR(10), p_recipient VARCHAR(10), p_subject VARCHAR(32), p_dir INT, p_act INT)
BEGIN
    DECLARE v_guid,v_count,v_total,v_result INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID,MemoCount,MemoTotal INTO v_guid,v_count,v_total FROM T_FriendMain WHERE Name=p_recipient FOR UPDATE;
    IF v_guid IS NULL THEN SET v_result=2;
    ELSEIF v_total>=50 THEN SET v_result=5;
    ELSEIF COALESCE((SELECT cLevel FROM `Character` WHERE Name=p_recipient),0)<6 THEN SET v_result=6;
    ELSE
        SET v_result=COALESCE(v_count,10)+1;
        UPDATE T_FriendMain SET MemoCount=v_result,MemoTotal=COALESCE(v_total,0)+1 WHERE GUID=v_guid;
        INSERT INTO T_FriendMail (MemoIndex,GUID,FriendName,wDate,Subject,bRead,Dir,Act)
            VALUES (v_result,v_guid,p_sender,NOW(),p_subject,0,p_dir,p_act);
    END IF;
    COMMIT;
    SELECT v_result AS MemoIndex,v_guid AS GUID;
END$$

DROP PROCEDURE IF EXISTS WZ_DelMail$$
CREATE PROCEDURE WZ_DelMail(p_name VARCHAR(10), p_index INT)
BEGIN
    DECLARE v_guid,v_result INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID INTO v_guid FROM T_FriendMain WHERE Name=p_name FOR UPDATE;
    IF v_guid IS NULL THEN SET v_result=2;
    ELSE
        DELETE FROM T_FriendMail WHERE GUID=v_guid AND MemoIndex=p_index;
        IF ROW_COUNT()=0 THEN SET v_result=4;
        ELSE
            UPDATE T_FriendMain SET MemoTotal=GREATEST(0,MemoTotal-1) WHERE GUID=v_guid;
            SET v_result=1;
        END IF;
    END IF;
    COMMIT;
    SELECT v_result AS Result;
END$$

DROP PROCEDURE IF EXISTS SP_REG_CC_OFFLINE_GIFT$$
CREATE PROCEDURE SP_REG_CC_OFFLINE_GIFT(p_account VARCHAR(10), p_name VARCHAR(10), p_server INT)
BEGIN
    DECLARE v_gift, v_kind INT DEFAULT NULL;
    DECLARE v_label VARCHAR(50) DEFAULT '';
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT 0 AS ResultCode, '' AS GiftName; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    IF NOT EXISTS (SELECT 1 FROM T_CC_OFFLINE_GIFT WHERE AccountID=p_account) THEN
        SELECT Guid, GiftKind INTO v_gift, v_kind FROM T_CC_OFFLINE_GIFT
            WHERE Date_Give<NOW() AND RegCheck=0 ORDER BY Guid LIMIT 1 FOR UPDATE;
        IF v_gift IS NOT NULL THEN
            UPDATE T_CC_OFFLINE_GIFT SET Server=p_server,AccountID=p_account,CharName=p_name,Date_Reg=NOW(),RegCheck=1 WHERE Guid=v_gift;
            SELECT GiftName INTO v_label FROM T_CC_OFFLINE_GIFTNAME WHERE GiftKind=v_kind;
        END IF;
    END IF;
    COMMIT;
    SELECT (v_gift IS NOT NULL) AS ResultCode, v_label AS GiftName;
END$$

DROP PROCEDURE IF EXISTS SP_REG_DL_OFFLINE_GIFT$$
CREATE PROCEDURE SP_REG_DL_OFFLINE_GIFT(p_account VARCHAR(10), p_name VARCHAR(10), p_server INT)
BEGIN
    DECLARE v_gift, v_kind INT DEFAULT NULL;
    DECLARE v_label VARCHAR(50) DEFAULT '';
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT 0 AS ResultCode, '' AS GiftName; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    IF NOT EXISTS (SELECT 1 FROM T_DL_OFFLINE_GIFT WHERE AccountID=p_account) THEN
        SELECT Guid, GiftKind INTO v_gift, v_kind FROM T_DL_OFFLINE_GIFT
            WHERE Date_Give<NOW() AND RegCheck=0 ORDER BY Guid LIMIT 1 FOR UPDATE;
        IF v_gift IS NOT NULL THEN
            UPDATE T_DL_OFFLINE_GIFT SET Server=p_server,AccountID=p_account,CharName=p_name,Date_Reg=NOW(),RegCheck=1 WHERE Guid=v_gift;
            SELECT GiftName INTO v_label FROM T_DL_OFFLINE_GIFTNAME WHERE GiftKind=v_kind;
        END IF;
    END IF;
    COMMIT;
    SELECT (v_gift IS NOT NULL) AS ResultCode, v_label AS GiftName;
END$$

DROP PROCEDURE IF EXISTS SP_REG_HT_OFFLINE_GIFT$$
CREATE PROCEDURE SP_REG_HT_OFFLINE_GIFT(p_account VARCHAR(10), p_name VARCHAR(10), p_server INT)
BEGIN
    DECLARE v_gift, v_kind INT DEFAULT NULL;
    DECLARE v_label VARCHAR(50) DEFAULT '';
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT 0 AS ResultCode, '' AS GiftName; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    IF NOT EXISTS (SELECT 1 FROM T_HT_OFFLINE_GIFT WHERE AccountID=p_account) THEN
        SELECT Guid, GiftKind INTO v_gift, v_kind FROM T_HT_OFFLINE_GIFT
            WHERE Date_Give<NOW() AND RegCheck=0 ORDER BY Guid LIMIT 1 FOR UPDATE;
        IF v_gift IS NOT NULL THEN
            UPDATE T_HT_OFFLINE_GIFT SET Server=p_server,AccountID=p_account,CharName=p_name,Date_Reg=NOW(),RegCheck=1 WHERE Guid=v_gift;
            SELECT GiftName INTO v_label FROM T_HT_OFFLINE_GIFTNAME WHERE GiftKind=v_kind;
        END IF;
    END IF;
    COMMIT;
    SELECT (v_gift IS NOT NULL) AS ResultCode, v_label AS GiftName;
END$$

DROP PROCEDURE IF EXISTS SP_REG_RINGGIFT$$
CREATE PROCEDURE SP_REG_RINGGIFT(p_account VARCHAR(10), p_section INT)
BEGIN
    DECLARE v_gift, v_kind INT DEFAULT NULL;
    DECLARE v_result INT DEFAULT 3;
    DECLARE EXIT HANDLER FOR 1062 BEGIN ROLLBACK; SELECT 2 AS RegResult, 0 AS GiftKind; END;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT GUID,GiftKind INTO v_gift,v_kind FROM T_RingEvent_OfflineGift WHERE GiftSection=p_section AND RegisterDate IS NULL
        ORDER BY GUID LIMIT 1 FOR UPDATE;
    IF v_gift IS NOT NULL AND (SELECT COUNT(*) FROM T_RingEvent_OfflineGift WHERE GiftSection=p_section
           AND RegisterDate>=CURRENT_DATE AND RegisterDate<CURRENT_DATE+INTERVAL 1 DAY)<IF(p_section=0,2,5) THEN
        IF EXISTS (SELECT 1 FROM T_RingEvent_OfflineGift WHERE AccountID=p_account) THEN SET v_result=2;
        ELSE
            UPDATE T_RingEvent_OfflineGift SET AccountID=p_account,RegisterDate=NOW() WHERE GUID=v_gift AND GiftSection=p_section;
            SET v_result=1;
        END IF;
    END IF;
    COMMIT;
    SELECT v_result AS RegResult, IF(v_result=1,v_kind,0) AS GiftKind;
END$$

DROP PROCEDURE IF EXISTS SP_REG_SERIAL$$
CREATE PROCEDURE SP_REG_SERIAL(p_account VARCHAR(10), p_member INT, p_s1 CHAR(4), p_s2 CHAR(4), p_s3 CHAR(4))
BEGIN
    DECLARE v_count,v_claimed,v_section INT DEFAULT NULL;
    DECLARE v_result INT DEFAULT 3;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    INSERT INTO T_RegCount_Check (AccountID,RegCount) VALUES (p_account,0) ON DUPLICATE KEY UPDATE AccountID=VALUES(AccountID);
    SELECT RegCount INTO v_count FROM T_RegCount_Check WHERE AccountID=p_account FOR UPDATE;
    IF v_count>=20 THEN SET v_result=2;
    ELSE
        UPDATE T_RegCount_Check SET RegCount=RegCount+1 WHERE AccountID=p_account;
        SELECT F_RegisterCheck,F_Register_Section INTO v_claimed,v_section FROM T_Serial_Bank
            WHERE P_Serial_1=p_s1 AND P_Serial_2=p_s2 AND P_Serial_3=p_s3 FOR UPDATE;
        IF v_claimed=0 THEN
            UPDATE T_Serial_Bank SET F_Member_Guid=p_member,F_Member_Id=p_account,F_RegisterCheck=1,F_Register_Date=NOW()
                WHERE P_Serial_1=p_s1 AND P_Serial_2=p_s2 AND P_Serial_3=p_s3;
            UPDATE T_RegCount_Check SET RegAlready=1 WHERE AccountID=p_account;
            SET v_result=0;
        ELSEIF v_claimed=1 THEN SET v_result=1;
        END IF;
    END IF;
    COMMIT;
    SELECT v_result AS RegResult, IF(v_result=0,v_section,0) AS F_Register_Section;
END$$

DELIMITER ;
