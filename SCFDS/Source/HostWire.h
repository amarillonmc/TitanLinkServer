#pragma once
#include <stdint.h>

namespace HostWire {
enum { Head=0xE7, Version=1 };
enum Op : uint8_t {
    Register=1, Registered, Lobby, Claim, Prepare, Released, Granted, Cancel,
    Unregister, Denied, Save, Saved, Abort, Login, Hello, Supported
};
#pragma pack(push,1)
struct Packet {
    uint8_t c,size,head,version,op,result;
    int16_t source,claimant;
    uint64_t lease,ticket,connection;
    int32_t dbNumber,userNumber;
    char account[11],character[11],personalId[14];
};
#pragma pack(pop)
static_assert(sizeof(Packet)==78,"host wire layout");
inline Packet Make(Op op) {
    Packet p={};
    p.c=0xC1; p.size=sizeof(p); p.head=Head; p.version=Version; p.op=op;
    p.source=p.claimant=-1;
    return p;
}
}
