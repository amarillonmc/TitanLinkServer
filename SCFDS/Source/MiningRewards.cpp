#include "stdafx.h"
#include "MiningRewards.h"
#include "ServerManager.h"
#include <string>

namespace MiningData {
using namespace MiningWire;
namespace {
void Key(const BatchId& id,char (&out)[36]) {
    const char digits[]="0123456789ABCDEF";
    out[0]='X'; out[1]='\'';
    for (unsigned int i=0;i<sizeof(id.bytes);++i) {
        out[2+2*i]=digits[id.bytes[i]>>4]; out[3+2*i]=digits[id.bytes[i]&15];
    }
    out[34]='\''; out[35]=0;
}
bool InsertItems(CQuery& db,const Batch& b) {
    std::string values;
    for (unsigned int i=0;i<b.lineCount;++i) {
        const Line& line=b.lines[i];
        const GremoryWire::RewardSpec& r=line.item;
        char tuple[384];
        CQuery::FormatSql(tuple,sizeof(tuple),"('%s','%s',%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d)",
            b.account,b.name,r.zen,r.vip,(int)r.item,(int)r.level,(int)r.opt,(int)r.luck,(int)r.skill,(int)r.dur,
            (int)r.excellent,(int)r.ancient,(int)r.joh,(int)r.sockets[0],(int)r.sockets[1],(int)r.sockets[2],
            (int)r.sockets[3],(int)r.sockets[4],(int)r.days,(int)r.forever);
        if (!tuple[0]) return false;
        for (unsigned int copy=0;copy<line.count;++copy) {
            if (!values.empty()) values+=',';
            values+=tuple;
        }
    }
    bool ok=db.ExecQuery("INSERT INTO Titan_Rewards(AccountID,Name,Zen,VIPMoney,Num,Lvl,Opt,Luck,Skill,Dur,Excellent,"
        "Ancient,JOH,Sock1,Sock2,Sock3,Sock4,Sock5,Days,SerialFFFFFFFE) VALUES %s",values.c_str())!=FALSE;
    db.Close(); return ok;
}
Status Write(CQuery& db,const Batch& b,int length) {
    char key[36]; Key(b.id,key);
    bool ok=db.SetAsBinary("SET @tt_mining_payload=?",reinterpret_cast<const BYTE*>(&b),length)!=FALSE;
    db.Close();
    if (!ok) return Retry;
    ok=db.ExecQuery("INSERT INTO TT_MiningSettlement(BatchId,AccountID,Name,Payload,StatusCode) VALUES(%s,'%s','%s',@tt_mining_payload,0) "
        "ON DUPLICATE KEY UPDATE BatchId=VALUES(BatchId)",key,b.account,b.name)!=FALSE;
    db.Close();
    if (!ok) return Retry;
    ok=db.ExecQuery("SELECT StatusCode,Payload=@tt_mining_payload AS SameBatch FROM TT_MiningSettlement WHERE BatchId=%s FOR UPDATE",key)
        && db.Fetch()==SQL_SUCCESS;
    const int status=ok?(int)db.GetAsInteger("StatusCode"):Retry;
    const bool same=ok && db.GetAsInteger("SameBatch")==1;
    db.Close();
    if (!ok) return Retry;
    if (!same) return Conflict;
    if (status==Committed || status==RecipientMissing) return (Status)status;
    if (status!=Request) return Retry;
    // Ordering settlement against deleting the character keeps role rewards
    // and their existing cleanup trigger in the same transaction order.
    ok=db.ExecQuery("SELECT COUNT(*) AS Owners FROM `Character` WHERE AccountID='%s' AND Name='%s' FOR UPDATE",b.account,b.name)
        && db.Fetch()==SQL_SUCCESS;
    const bool exists=ok && db.GetAsInteger("Owners")==1;
    db.Close();
    if (!ok || (exists && !InsertItems(db,b))) return Retry;
    Status result=exists?Committed:RecipientMissing;
    ok=db.ExecQuery("UPDATE TT_MiningSettlement SET StatusCode=%d WHERE BatchId=%s",(int)result,key)!=FALSE;
    db.Close();
    return ok?result:Retry;
}
}
Status Store(cDataServer* server,const Batch& b,int length) {
    if (length<0 || !Valid(b,(unsigned int)length) || b.status!=Request || !server->db.BeginTransaction()) return Retry;
    Status status=Write(server->db,b,length);
    bool committed=server->db.EndTransaction(status!=Retry && status!=Conflict)!=FALSE;
    return committed?status:Retry;
}
void Receive(cDataServer* server,int connection,const unsigned char* packet,int length) {
    if (!packet || length<(int)Size(1) || length>(int)sizeof(Batch)) return;
    Batch b;
    memcpy(&b,packet,length);
    if (!Valid(b,(unsigned int)length) || b.status!=Request) return;
    b.status=Store(server,b,length);
    server->DataSend(connection,reinterpret_cast<BYTE*>(&b),length);
}
}
