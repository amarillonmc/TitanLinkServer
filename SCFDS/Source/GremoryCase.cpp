#include "stdafx.h"
#include "GremoryCase.h"
#include "GremoryWire.h"
#include "ServerManager.h"
#include "winutil.h"

namespace GremoryData {
using namespace GremoryWire;
namespace {
void KeyLiteral(const Session& session,char (&hex)[36]);
Result GrantReward(CQuery& db, const Request& p) {
    if ((p.item != 14*512+13 && p.item != 14*512+14 && p.item != 12*512+15 && p.item != 14*512+16)
        || p.days < 1 || p.days > 90 || p.accountWide > 1) return Missing;
    if (!db.BeginTransaction()) return Unavailable;
    bool inserted = db.ExecQuery("INSERT INTO TT_GremoryReward (EventSerial,AccountID,OwnerName,ItemType,ExpiresAt) "
        "SELECT %d,AccountID,IF(%d=1,NULL,Name),%d,DATE_ADD(UTC_TIMESTAMP(),INTERVAL %d DAY) FROM `Character` "
        "WHERE AccountID='%s' AND Name='%s' ON DUPLICATE KEY UPDATE EventSerial=TT_GremoryReward.EventSerial",
        p.value,(int)p.accountWide,(int)p.item,(int)p.days,p.account,p.name) != FALSE;
    db.Close();
    if (!inserted) { db.EndTransaction(false); return Unavailable; }
    bool exists = db.ExecQuery("SELECT RewardId FROM TT_GremoryReward WHERE EventSerial=%d AND AccountID='%s' "
        "AND (OwnerName IS NULL OR OwnerName='%s') AND ItemType=%d",p.value,p.account,p.name,(int)p.item)
        && db.Fetch() == SQL_SUCCESS;
    int legacyId=exists?(int)db.GetAsInteger("RewardId"):0;
    db.Close();
    if (!legacyId) { db.EndTransaction(false); return Unavailable; }
    bool mapped=db.ExecQuery("CALL TT_MaterializeAward(%d)",legacyId)!=FALSE;
    db.Close();
    return db.EndTransaction(mapped) && mapped ? Ok : Unavailable;
}
Result ListRewards(CQuery& db, const Request& p, Reply& r) {
    if (p.value > INT_MAX/PageSize) return Missing;
    bool ok = db.ExecQuery("SELECT RewardId,ItemType,TIMESTAMPDIFF(HOUR,UTC_TIMESTAMP(),ExpiresAt)+1 AS HoursLeft,"
        "ReservedFor IS NOT NULL AS Queued FROM TT_GremoryReward WHERE EXISTS(SELECT 1 FROM TT_LegacyAvailable K WHERE K.LegacyId=TT_GremoryReward.RewardId) AND AccountID='%s' "
        "AND (OwnerName IS NULL OR OwnerName='%s') AND ClaimedAt IS NULL AND ExpiresAt>UTC_TIMESTAMP() "
        "ORDER BY RewardId LIMIT %d OFFSET %d",p.account,p.name,(int)PageSize+1,(p.value-1)*PageSize) != FALSE;
    if (ok) {
        while (db.Fetch() == SQL_SUCCESS) {
            if (r.count == PageSize) { r.more = 1; break; }
            Entry& e = r.entries[r.count++];
            e.id = db.GetAsInteger("RewardId");
            e.item = (uint16_t)db.GetAsInteger("ItemType");
            e.hours = (int16_t)db.GetAsInteger("HoursLeft");
            e.queued = db.GetAsInteger("Queued") != 0;
        }
    }
    db.Close();
    return ok ? Ok : Unavailable;
}
bool ReadSpec(CQuery& db,RewardSpec& s) {
    int num=(int)db.GetAsInteger("Num"),days=(int)db.GetAsInteger("Days");
    s.item=num==-1?0xFFFF:(WORD)num;
    s.level=(BYTE)db.GetAsInteger("Lvl"); s.opt=(BYTE)db.GetAsInteger("Opt");
    s.luck=(BYTE)db.GetAsInteger("Luck"); s.skill=(BYTE)db.GetAsInteger("Skill");
    s.dur=(BYTE)db.GetAsInteger("Dur"); s.excellent=(BYTE)db.GetAsInteger("Excellent");
    s.ancient=(BYTE)db.GetAsInteger("Ancient"); s.joh=(BYTE)db.GetAsInteger("JOH");
    static const char* const socketNames[]={"Sock1","Sock2","Sock3","Sock4","Sock5"};
    for (int i=0;i<5;++i) s.sockets[i]=(BYTE)db.GetAsInteger(socketNames[i]);
    s.days=(WORD)days; s.forever=(BYTE)db.GetAsInteger("SerialFFFFFFFE");
    s.zen=(int)db.GetAsInteger("Zen"); s.vip=(int)db.GetAsInteger("VIPMoney");
    return ((num>=0 && num<8192) || num==-1 || num==65535) && days>=0 && s.forever<=1 && s.zen>=0 && s.vip>=0;
}
void Lookup(cDataServer* server,int connection,const LookupRequest& req) {
    if (req.marker!=0xC1 || req.length!=sizeof(req) || req.head!=Head || req.player<0 || req.window>1 ||
        req.account[10] || req.name[10] || !req.account[0] || !req.name[0] || req.session.magic!=LoginTag ||
        req.value<0 || (req.action==SharedList && (!req.value || req.value>INT_MAX/PageSize)) ||
        (req.action==Inspect && !req.attempt)) return;
    LookupReply r={}; r.request=req; r.request.length=sizeof(r); r.result=Unavailable;
    CQuery& db=server->db;
    bool ok=db.ExecQuery("CALL TT_IndexRewards('%s')",req.account)!=FALSE;
    db.Close();
    if (ok) {
        const bool list=req.action==SharedList;
        // Numeric filter always comes from a validated integer; account/role strings
        // retain CQuery's parameter encoding for legacy CP936 names.
        char key[36]; KeyLiteral(req.session,key);
        ok=db.ExecQuery("SELECT V.*,IF(V.ExpiresAt IS NULL,-1,TIMESTAMPDIFF(HOUR,UTC_TIMESTAMP(),V.ExpiresAt)+1) AS HoursLeft,"
            "V.ReservedFor IS NOT NULL AS Queued FROM TT_SharedRewards V JOIN TT_GremorySession S ON S.Name='%s' AND S.SessionKey=%s "
            "JOIN `Character` C ON C.Name=S.Name AND C.AccountID=V.AccountID WHERE V.AccountID='%s' AND (V.Name='' OR V.Name='%s') "
            "AND (V.ExpiresAt IS NULL OR V.ExpiresAt>UTC_TIMESTAMP()) AND (V.ReservedFor IS NULL OR V.ReservedFor='%s') "
            "AND (%d=0 OR V.RewardId=%d) ORDER BY V.ID LIMIT %d OFFSET %d",req.name,key,req.account,req.name,req.name,
            list?0:req.value,req.value,list?PageSize+1:1,list?(req.value-1)*PageSize:0)!=FALSE;
        if (ok) {
            r.result=Ok;
            while (db.Fetch()==SQL_SUCCESS) {
                if (r.count==PageSize) { r.more=1; break; }
                SharedEntry& e=r.entries[r.count++];
                e.id=(int)db.GetAsInteger("RewardId"); e.hours=(short)db.GetAsInteger("HoursLeft"); e.queued=(BYTE)db.GetAsInteger("Queued");
                if (!ReadSpec(db,e.reward) && !list) r.result=InvalidReward;
            }
            if (!list && !r.count) r.result=Missing;
        }
        db.Close();
    }
    server->DataSend(connection,(BYTE*)&r,sizeof(r));
}
Result ReserveReward(CQuery& db, const Request& p) {
    if (p.slot < BagStart || p.slot >= BagStart+BagCells || p.layout[p.slot-BagStart] != 0xFFFF) return NoSpace;
    // Build a binary SQL literal solely from fixed-width integer nibbles.
    static const char digits[] = "0123456789ABCDEF";
    char literal[4+4*BagCells] = {'X','\''};
    int at = 2;
    for (int i=0;i<BagCells;++i) {
        uint16_t kind = p.layout[i];
        for (int shift=0;shift<16;shift+=8) {
            literal[at++] = digits[(kind>>(shift+4)) & 15];
            literal[at++] = digits[(kind>>shift) & 15];
        }
    }
    literal[at++] = '\''; literal[at] = 0;
    Result status = Unavailable;
    if (db.ExecQuery("CALL TT_GremoryReserve('%s','%s',%d,%d,%s)",p.account,p.name,p.value,(int)p.slot,literal)
        && db.Fetch() == SQL_SUCCESS) {
        int code = db.GetAsInteger("StatusCode");
        if (code == Ok || code == Missing || code == AlreadyQueued) status = (Result)code;
    }
    db.Close();
    return status;
}
}
void Receive(cDataServer* server, int connection, const unsigned char* packet, int length) {
    if (length==sizeof(LookupRequest) && (packet[3]==SharedList || packet[3]==Inspect)) {
        LookupRequest r; memcpy(&r,packet,sizeof(r)); Lookup(server,connection,r); return;
    }
    if (length != LegacyRequestSize && length != sizeof(Request)) return;
    Request p = {};
    memcpy(&p,packet,length);
    if (p.marker != 0xC1 || p.length != length || p.head != Head || p.player < 0 || p.value <= 0
        || !p.account[0] || p.account[10] || !p.name[0] || p.name[10] || p.window > 1) return;
    Reply r = {};
    r.marker=0xC1; r.length=length == LegacyRequestSize ? LegacyReplySize : sizeof(r); r.head=Head; r.action=p.action;
    r.player=p.player; r.value=p.value; r.window=p.window;
    r.windowRequestId=p.window ? p.windowRequestId : 0;
    memcpy(r.account,p.account,sizeof(r.account)); memcpy(r.name,p.name,sizeof(r.name));
    switch(p.action) {
    case Grant: r.result=GrantReward(server->db,p); break;
    case List: r.result=ListRewards(server->db,p,r); break;
    case Claim: r.result=ReserveReward(server->db,p); break;
    default: return;
    }
    server->DataSend(connection,(BYTE*)&r,r.length);
}
void Deliver(cDataServer* server, const char* account, const char* encodedName) {
    char user[11]={}, name[11]={};
    memcpy(user,account,10); memcpy(name,encodedName,10);
    BuxConvert(name,10);
    if (!user[0] || !name[0]) return;
    server->db.ExecQuery("CALL TT_GremoryDeliver('%s','%s')",user,name);
    server->db.Close();
}
namespace {
volatile LONG sessionSchema,sharedSchema;
bool HasSchema(CQuery& db,volatile LONG& cache,const char* table) {
    LONG cached=InterlockedCompareExchange(&cache,0,0);
    if (cached) return cached==2;
    bool read=db.ExecQuery("SELECT COUNT(*) AS n FROM information_schema.tables WHERE TABLE_SCHEMA=DATABASE() "
        "AND TABLE_NAME='%s'",table) && db.Fetch()==SQL_SUCCESS;
    bool exists=read && db.GetAsInteger("n")!=0;
    db.Close();
    if (read) InterlockedCompareExchange(&cache,exists?2:1,0);
    return exists;
}
void KeyLiteral(const Session& session,char (&hex)[36]) {
    static const char digits[]="0123456789ABCDEF";
    hex[0]='X'; hex[1]='\'';
    for (int i=0;i<16;++i) { hex[i*2+2]=digits[session.key[i]>>4]; hex[i*2+3]=digits[session.key[i]&15]; }
    hex[34]='\''; hex[35]=0;
}
}
void Open(cDataServer* server,int connection,int player,const char* account,const char* encodedName,const Session& session) {
    OnlineReply ack={};
    ack.marker=0xC1; ack.length=sizeof(ack); ack.head=Head; ack.action=SessionReady;
    ack.tag.session=session; ack.tag.player=(short)player; memcpy(ack.tag.account,account,10);
    memcpy(ack.name,encodedName,10); BuxConvert(ack.name,10);
    char key[36]; KeyLiteral(session,key);
    CQuery& db=server->db;
    bool started=db.BeginTransaction()!=FALSE;
    bool ok=started && db.ExecQuery("SELECT DbVersion FROM `Character` WHERE Name='%s' AND AccountID='%s' FOR UPDATE",ack.name,ack.tag.account)
        && db.Fetch()==SQL_SUCCESS;
    if (ok) ack.item=(WORD)db.GetAsInteger("DbVersion");
    db.Close();
    if (ok) ok=db.ExecQuery("INSERT INTO TT_GremorySession (Name,SessionKey,LastSave) "
        "SELECT Name,%s,0 FROM `Character` WHERE Name='%s' AND AccountID='%s' "
        "ON DUPLICATE KEY UPDATE LastSave=IF(SessionKey=VALUES(SessionKey),LastSave,0),"
        "LastFullSave=IF(SessionKey=VALUES(SessionKey),LastFullSave,0),SessionKey=VALUES(SessionKey)",
        key,ack.name,ack.tag.account)!=FALSE;
    db.Close();
    if (ok) {
        ok=db.ExecQuery("INSERT INTO TT_RewardWallet(Name,SessionKey,VipMirror) SELECT '%s',%s,SCFVipMoney FROM MEMB_INFO WHERE memb___id='%s' "
            "ON DUPLICATE KEY UPDATE LastZen=IF(SessionKey=VALUES(SessionKey),LastZen,0),LastVip=IF(SessionKey=VALUES(SessionKey),LastVip,0),"
            "LastExtra=IF(SessionKey=VALUES(SessionKey),LastExtra,0),VipMirror=IF(SessionKey=VALUES(SessionKey),VipMirror,VALUES(VipMirror)),"
            "SessionKey=VALUES(SessionKey)",ack.name,key,ack.tag.account)!=FALSE;
        db.Close();
    }
    if (ok) {
        ok=db.ExecQuery("INSERT INTO TT_RewardAccountFence(AccountID) VALUES('%s') ON DUPLICATE KEY UPDATE AccountID=VALUES(AccountID)",ack.tag.account)!=FALSE;
        db.Close();
    }
    if (started) ok=(db.EndTransaction(ok)!=FALSE) && ok;
    ack.result=ok?Ok:Unavailable;
    if (ok) { InterlockedExchange(&sessionSchema,2); InterlockedExchange(&sharedSchema,2); }
    server->DataSend(connection,(BYTE*)&ack,sizeof(ack));
}
void LegacySelection(cDataServer* server,const char* account,const char* encodedName) {
    CQuery& db=server->db;
    if (!HasSchema(db,sessionSchema,"TT_GremorySession")) return;
    char user[11]={},name[11]={}; memcpy(user,account,10); memcpy(name,encodedName,10); BuxConvert(name,10);
    if (!db.BeginTransaction()) return;
    bool ok=db.ExecQuery("SELECT Name FROM `Character` WHERE Name='%s' AND AccountID='%s' FOR UPDATE",name,user) && db.Fetch()==SQL_SUCCESS;
    db.Close();
    if (ok) { ok=db.ExecQuery("DELETE FROM TT_GremorySession WHERE Name='%s'",name)!=FALSE; db.Close(); }
    if (ok && HasSchema(db,sharedSchema,"TT_RewardAccountFence")) {
        ok=db.ExecQuery("DELETE FROM TT_RewardAccountFence WHERE AccountID='%s'",user)!=FALSE; db.Close();
    }
    db.EndTransaction(ok);
}
const SaveTag* Tag(const unsigned char* packet,int length,int baseSize) {
    if (length!=baseSize+sizeof(SaveTag)) return NULL;
    const SaveTag* tag=(const SaveTag*)(packet+baseSize);
    return tag->session.magic==LoginTag && tag->sequence>0 && tag->account[0] && !tag->account[10] ? tag : NULL;
}
WriteResult AccountExtra(cDataServer* server,const char* account,const SaveTag* tag,int& vip) {
    CQuery& db=server->db;
    if (!tag) {
        if (!HasSchema(db,sharedSchema,"TT_RewardAccountFence")) return Written;
        bool ok=db.ExecQuery("SELECT AccountID FROM TT_RewardAccountFence WHERE AccountID='%s' FOR UPDATE",account)!=FALSE;
        bool tagged=ok && db.Fetch()==SQL_SUCCESS;
        db.Close();
        return ok?(tagged?Ignored:Written):Failed;
    }
    if (!tag->name[0] || tag->name[10] || strcmp(tag->account,account) || vip!=tag->vip) return Failed;
    char key[36]; KeyLiteral(tag->session,key);
    bool ok=db.ExecQuery("CALL TT_SharedExtra('%s','%s',%s,%d,%d,%d,%d,%d,%d)",tag->name,account,key,tag->sequence,
        tag->rewardId,tag->attempt,(int)tag->slot,vip,tag->vipBase) && db.Fetch()==SQL_SUCCESS;
    bool accepted=ok && db.GetAsInteger("Accepted")!=0;
    if (accepted) vip=(int)db.GetAsInteger("VipMoney");
    db.Close();
    return ok?(accepted?Written:Ignored):Failed;
}
WriteResult Write(cDataServer* server,const char* name,const BYTE* bag,int size,bool full,const SaveTag* tag,OnlineReply& ack) {
    CQuery& db=server->db;
    if (!tag) {
        // A pre-upgrade or disabled GS may still have an old packet in flight
        // after a newer GS selected this character and registered its session.
        if (HasSchema(db,sessionSchema,"TT_GremorySession")) {
            bool read=db.ExecQuery("SELECT S.Name IS NOT NULL AS Tagged FROM `Character` C "
                "LEFT JOIN TT_GremorySession S ON S.Name=C.Name WHERE C.Name='%s' FOR UPDATE",name) && db.Fetch()==SQL_SUCCESS;
            bool tagged=read && db.GetAsInteger("Tagged")!=0;
            db.Close();
            if (!read) return Failed;
            if (tagged) return Ignored;
        }
        char sql[160];
        CQuery::FormatSql(sql,sizeof(sql),"UPDATE `Character` SET Inventory=? WHERE Name='%s'",name);
        bool ok=db.SetAsBinary(sql,bag,size)!=FALSE; db.Close();
        return ok?Written:Failed;
    }
    ack.marker=0xC1; ack.length=sizeof(ack); ack.head=Head; ack.action=OnlineClaim;
    ack.tag=*tag; memcpy(ack.name,name,10); ack.result=Unavailable;
    // A single CQuery transaction keeps the connection-local binary parameter
    // and the row locks together through the enclosing full or inventory save.
    bool ok=db.SetAsBinary("SET @tt_gremory_bag=?",bag,size)!=FALSE;
    db.Close();
    if (!ok) return Failed;
    char key[36]; KeyLiteral(tag->session,key);
    WriteResult result=Failed;
    bool shared=tag->name[0]!=0;
    if (shared && (tag->name[10] || strcmp(tag->name,name))) return Failed;
    if (shared) {
        const RewardSpec& s=tag->reward;
        char signature[180],bytes[36];
        sprintf_s(signature,"%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%d,%d",s.item,s.level,s.opt,s.luck,s.skill,s.dur,
            s.excellent,s.ancient,s.joh,s.sockets[0],s.sockets[1],s.sockets[2],s.sockets[3],s.sockets[4],s.days,s.forever,s.zen,s.vip);
        Session raw={}; memcpy(raw.key,tag->itemBytes,16); KeyLiteral(raw,bytes);
        ok=db.ExecQuery("CALL TT_SharedSave('%s','%s',%s,%d,%d,%d,%d,%d,%d,%d,%d,'%s',%s,%d,%d,%d,@tt_gremory_bag)",
            name,tag->account,key,tag->sequence,(int)full,tag->rewardId,tag->attempt,(int)tag->slot,(int)tag->bagEnd,
            (int)tag->width,(int)tag->height,signature,bytes,tag->zen,tag->vip,tag->vipBase)!=FALSE;
    } else {
        ok=db.ExecQuery("CALL TT_GremorySave('%s','%s',%s,%d,%d,%d,%d,%d,%d,@tt_gremory_bag)",
            name,tag->account,key,tag->sequence,(int)full,tag->rewardId,tag->attempt,(int)tag->slot,(int)tag->bagEnd)!=FALSE;
    }
    if (ok && db.Fetch()==SQL_SUCCESS) {
        result=db.GetAsInteger("Accepted")?Written:Ignored;
        ack.result=(BYTE)db.GetAsInteger("StatusCode"); ack.item=(WORD)db.GetAsInteger("ItemType");
        ack.serial=(int)db.GetAsInteger64("ItemSerial");
        if (shared) {
            ack.zenAdded=(int)db.GetAsInteger("ZenAdded"); ack.vipAdded=(int)db.GetAsInteger("VipAdded");
            char hex[40]={}; db.GetAsString("Gem",hex);
            if (strlen(hex)==32) {
                for (int i=0;i<16;++i) {
                    char pair[]={hex[i*2],hex[i*2+1],0};
                    ack.itemBytes[i]=(BYTE)strtoul(pair,NULL,16);
                }
            }
        }
    }
    db.Close();
    return result;
}
void Ack(cDataServer* server,int connection,const OnlineReply& ack,bool committed) {
    if (ack.action!=OnlineClaim || !ack.tag.rewardId) return;
    OnlineReply reply=ack;
    if (!committed) reply.result=Unavailable;
    server->DataSend(connection,(BYTE*)&reply,sizeof(reply));
}
}
