#include "stdafx.h"
#include "config.h"
#include "JSProtocol.h"
#include "HostLink.h"
#include <map>
#include <string>

namespace {
using HostWire::Packet;
enum Phase { Hosting, InLobby, Preparing, Saved, Transferred };
struct Lease {
    Packet p;
    Phase phase;
    int from,to;
    ULONGLONG deadline;
    std::string ip;
};
std::map<std::string,Lease> leases;
// Final replies survive the new player's ordinary logout/re-host. A delayed
// source retry may only resume its old writer after an explicit cancellation.
struct Decision { Packet p; int from; bool committed; ULONGLONG until; };
std::map<uint64_t,Decision> decisions;
uint64_t nextTicket=0;
std::string Key(const char* account) {
    std::string key(account);
    if (!JSCaseSensitive) for (char& ch:key) ch=static_cast<char>(tolower(static_cast<unsigned char>(ch)));
    return key;
}
bool SameLease(const Lease& s,const Packet& p) {
    return s.p.lease==p.lease && s.p.source==p.source;
}
bool SameTicket(const Lease& s,const Packet& p) {
    return SameLease(s,p) && s.p.ticket!=0 && s.p.ticket==p.ticket &&
        s.p.connection==p.connection && s.p.claimant==p.claimant;
}
void Reply(cJoinServer* js,int line,Packet p,HostWire::Op op,bool result) {
    p.op=op; p.result=result?1:0;
    js->DataSend(line,reinterpret_cast<unsigned char*>(&p),sizeof(p));
}
void ResetClaim(Lease& s) {
    s.phase=Hosting; s.to=-1; s.deadline=0;
    s.p.ticket=s.p.connection=0; s.p.claimant=-1;
    s.ip.clear();
}
void Remember(const Lease& s,bool committed) {
    const ULONGLONG now=GetTickCount64();
    static ULONGLONG cleanup=0;
    if (now>=cleanup) {
        for (auto it=decisions.begin();it!=decisions.end();)
            if (it->second.until<=now) it=decisions.erase(it); else ++it;
        cleanup=now+30000;
    }
    decisions[s.p.ticket]={s.p,s.from,committed,now+180000};
}
void LateRelease(cJoinServer* js,int line,const Packet& p) {
    auto it=decisions.find(p.ticket);
    if (it==decisions.end()) { Reply(js,line,p,HostWire::Denied,false); return; }
    const Decision& d=it->second;
    if (d.from!=line || d.p.lease!=p.lease || d.p.connection!=p.connection ||
        d.p.source!=p.source || d.p.claimant!=p.claimant || Key(d.p.account)!=Key(p.account) ||
        strcmp(d.p.character,p.character)) return;
    auto active=leases.find(Key(p.account));
    const int owner=MuLoginFindUser(const_cast<char*>(p.account));
    const bool mayResume=active!=leases.end() && SameLease(active->second,p) &&
        active->second.phase!=Transferred && active->second.from==line && owner>=0 &&
        g_MuLoginUserData[owner].m_ServerCode==js->eObj[line].m_wServerCode &&
        g_MuLoginUserData[owner].iUserNumber==p.source;
    Reply(js,line,p,d.committed?HostWire::Released:(mayResume?HostWire::Abort:HostWire::Denied),d.committed);
}
void CancelClaim(cJoinServer* js,Lease& s) {
    Packet p=s.p;
    const int from=s.from,to=s.to;
    Remember(s,false);
    ResetClaim(s);
    Reply(js,from,p,HostWire::Abort,false);
    if (to!=from) Reply(js,to,p,HostWire::Abort,false);
}
bool Owns(cJoinServer* js,int line,int slot,char* account) {
    const int id=MuLoginFindUser(account);
    return id>=0 && g_MuLoginUserData[id].m_ServerCode==js->eObj[line].m_wServerCode &&
        g_MuLoginUserData[id].iUserNumber==slot;
}
}

std::recursive_mutex& HostLink::Mutex() {
    static std::recursive_mutex lock;
    return lock;
}
bool HostLink::Valid(const Packet& p) {
    return p.c==0xC1 && p.size==sizeof(p) && p.head==HostWire::Head && p.version==HostWire::Version &&
        p.account[0] && memchr(p.account,0,sizeof(p.account)) && memchr(p.character,0,sizeof(p.character));
}
bool HostLink::Hosted(const char* account) {
    auto it=leases.find(Key(account));
    return it!=leases.end() && it->second.phase!=Transferred;
}
bool HostLink::Lobby(cJoinServer* js,int line,const Packet* login,int number,const char* account,
        int dbNumber,int userNumber,const char* personalId,const char* ip) {
    auto it=leases.find(Key(account));
    if (it==leases.end() || it->second.phase==Transferred) return false;
    Lease& s=it->second;
    if (!login || !Valid(*login) || login->op!=HostWire::Login || !login->connection ||
        login->claimant!=number || Key(login->account)!=it->first) return false;
    if ((s.phase==InLobby || s.phase==Preparing || s.phase==Saved) && GetTickCount64()>=s.deadline)
        CancelClaim(js,s);
    if (s.phase!=Hosting) {
        if (s.phase==InLobby && s.to==line && s.p.claimant==number && s.p.connection==login->connection) {
            Reply(js,line,s.p,HostWire::Lobby,true);
            return true;
        }
        return false;
    }
    if (!Owns(js,s.from,s.p.source,s.p.account)) return false;
    s.phase=InLobby; s.to=line; s.deadline=GetTickCount64()+90000; s.ip=ip;
    s.p.ticket=++nextTicket; s.p.connection=login->connection; s.p.claimant=number;
    s.p.dbNumber=dbNumber; s.p.userNumber=userNumber;
    memcpy(s.p.personalId,personalId,13); s.p.personalId[13]=0;
    Reply(js,line,s.p,HostWire::Lobby,true);
    return true;
}

void HostLink::Receive(cJoinServer* js,int line,const unsigned char* data,int size) {
    if (size!=sizeof(Packet) || js->eObj[line].m_wServerCode<0) return;
    Packet p; memcpy(&p,data,sizeof(p));
    if (!Valid(p)) return;
    if (p.op==HostWire::Hello) {
        Reply(js,line,p,HostWire::Supported,true);
        return;
    }
    const std::string key=Key(p.account);
    auto it=leases.find(key);
    if (p.op==HostWire::Register) {
        bool ok=p.source>=0 && p.lease && p.character[0] && Owns(js,line,p.source,p.account);
        // A newly transferred player can opt into hosting again on this slot.
        if (ok && it!=leases.end() && it->second.phase==Transferred) {
            leases.erase(it); it=leases.end();
        }
        if (ok && it==leases.end()) {
            Lease s={};
            s.p=p; s.from=line; ResetClaim(s);
            leases.emplace(key,s);
        } else if (ok) {
            ok=it->second.from==line && SameLease(it->second,p) && !strcmp(it->second.p.character,p.character);
        }
        Reply(js,line,p,HostWire::Registered,ok);
        return;
    }
    if (it==leases.end()) {
        if (p.op==HostWire::Claim) Reply(js,line,p,HostWire::Denied,false);
        if (p.op==HostWire::Released) LateRelease(js,line,p);
        return;
    }
    Lease& s=it->second;
    if (p.op==HostWire::Unregister && s.from==line && SameLease(s,p) && s.phase!=Transferred &&
        !strcmp(s.p.character,p.character) && Owns(js,line,p.source,p.account)) {
        if (s.phase!=Hosting) CancelClaim(js,s);
        UserClose(js,p.account);
        return;
    }
    if (!SameTicket(s,p)) {
        if (p.op==HostWire::Released) LateRelease(js,line,p);
        if (p.op==HostWire::Claim) Reply(js,line,p,HostWire::Denied,false);
        return;
    }
    if (p.op==HostWire::Claim && line==s.to) {
        if (strcmp(s.p.character,p.character) || (s.phase!=InLobby && s.phase!=Preparing)) {
            Reply(js,line,p,HostWire::Denied,false); return;
        }
        if (GetTickCount64()>=s.deadline) { CancelClaim(js,s); return; }
        s.phase=Preparing; s.deadline=GetTickCount64()+60000;
        Reply(js,s.from,s.p,HostWire::Prepare,true);
    } else if ((p.op==HostWire::Cancel && line==s.to) || (p.op==HostWire::Abort && line==s.from)) {
        if (s.phase==Transferred) {
            if (p.op==HostWire::Cancel && Owns(js,s.to,s.p.claimant,s.p.account)) {
                char account[11]; memcpy(account,s.p.account,sizeof(account));
                UserClose(js,account);
            } else if (p.op==HostWire::Abort) {
                Reply(js,s.from,s.p,HostWire::Released,true);
            }
        } else CancelClaim(js,s);
    } else if (p.op==HostWire::Released && line==s.from && !strcmp(s.p.character,p.character)) {
        if (s.phase==Transferred) { Reply(js,s.from,s.p,HostWire::Released,true); return; }
        if (s.phase!=Saved || !Owns(js,s.from,s.p.source,s.p.account)) { CancelClaim(js,s); return; }
        const int to=s.to, from=s.from;
        const int id=MuLoginFindUser(s.p.account);
        if (!js->isConnected(to) || !js->db.ExecQuery("CALL WZ_CONNECT_MEMB('%s','%s','%s')",
                s.p.account,js->eObj[to].m_szServerName,s.ip.c_str())) {
            js->db.Close(); CancelClaim(js,s); return;
        }
        js->db.Fetch(); js->db.Close();
        g_MuLoginUserData[id].m_ServerCode=js->eObj[to].m_wServerCode;
        g_MuLoginUserData[id].iUserNumber=s.p.claimant;
        s.phase=Transferred;
        Remember(s,true);
        const Packet granted=s.p;
        Reply(js,from,granted,HostWire::Released,true);
        Reply(js,to,granted,HostWire::Granted,true);
    }
}

void HostLink::Removed(const char* account) {
    std::lock_guard<std::recursive_mutex> guard(Mutex());
    leases.erase(Key(account));
}
void HostLink::Disconnected(cJoinServer* js,int line) {
    std::lock_guard<std::recursive_mutex> guard(Mutex());
    for (auto it=decisions.begin();it!=decisions.end();)
        if (it->second.from==line) it=decisions.erase(it); else ++it;
    for (auto it=leases.begin();it!=leases.end();) {
        Lease& s=it->second;
        if (s.from==line && s.phase!=Transferred) {
            const int to=s.to;
            Packet p=s.p;
            it=leases.erase(it);
            if (Owns(js,line,p.source,p.account)) UserClose(js,p.account);
            if (to>=0 && to!=line) Reply(js,to,p,HostWire::Abort,false);
        } else if (s.to==line && s.phase==Transferred) {
            Packet p=s.p;
            it=leases.erase(it);
            if (Owns(js,line,p.claimant,p.account)) UserClose(js,p.account);
        } else {
            if (s.to==line && s.phase!=Transferred) {
                Packet p=s.p;
                const int from=s.from;
                ResetClaim(s); Reply(js,from,p,HostWire::Abort,false);
            }
            ++it;
        }
    }
}
bool HostLink::CanSave(int serverCode,const Packet& p,const char* name) {
    std::lock_guard<std::recursive_mutex> guard(Mutex());
    if (!Valid(p) || p.op!=HostWire::Save) return false;
    auto it=leases.find(Key(p.account));
    if (it==leases.end()) return false;
    const Lease& s=it->second;
    const int owner=MuLoginFindUser(const_cast<char*>(p.account));
    return owner>=0 && g_MuLoginUserData[owner].m_ServerCode==serverCode && g_MuLoginUserData[owner].iUserNumber==p.source &&
        (s.phase==Preparing || s.phase==Saved) && SameTicket(s,p) &&
        !strcmp(s.p.character,p.character) && !strncmp(name,p.character,11);
}
void HostLink::SaveDone(cDataServer* ds,int line,const Packet& request,bool committed) {
    Packet reply=request;
    {
        std::lock_guard<std::recursive_mutex> guard(Mutex());
        auto it=leases.find(Key(request.account));
        committed=committed && it!=leases.end() && SameTicket(it->second,request) &&
            (it->second.phase==Preparing || it->second.phase==Saved);
        if (committed) it->second.phase=Saved;
    }
    reply.op=HostWire::Saved; reply.result=committed?1:0;
    ds->DataSend(line,reinterpret_cast<unsigned char*>(&reply),sizeof(reply));
}
