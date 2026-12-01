#pragma once
#include "GremoryWire.h"
#include <string.h>

namespace MiningWire {
enum { Head=0x77, Version=1, MaxItems=256, MaxLines=MaxItems };
enum Status { Request, Committed, Retry, Conflict, RecipientMissing };
#pragma pack(push,1)
struct BatchId { uint8_t bytes[16]; };
struct Line { GremoryWire::RewardSpec item; uint16_t count; };
struct Batch {
    uint8_t marker,high,low,head,version,status;
    BatchId id;
    char account[11],name[11];
    uint16_t lineCount;
    Line lines[MaxLines];
};
#pragma pack(pop)
inline unsigned int Size(unsigned int lines) { return offsetof(Batch,lines)+lines*sizeof(Line); }
inline bool Valid(const Batch& b,unsigned int length) {
    static const BatchId empty={};
    if (length<Size(1) || length>sizeof(Batch) || b.marker!=0xC2 || b.head!=Head || b.version!=Version ||
        b.lineCount==0 || b.lineCount>MaxLines || Size(b.lineCount)!=length || (b.high*256u+b.low)!=length ||
        b.status>RecipientMissing || !b.account[0] || b.account[10] || !b.name[0] || b.name[10] ||
        !memcmp(&b.id,&empty,sizeof(empty))) return false;
    unsigned int count=0;
    for (unsigned int i=0;i<b.lineCount;++i) {
        const Line& line=b.lines[i];
        const GremoryWire::RewardSpec& r=line.item;
        if (!line.count || r.item>=8191 || r.level>15 || r.luck>1 || r.skill>1 || r.opt>7 || r.joh>15 ||
            r.days>32767 || r.forever>1 || r.zen<0 || r.vip<0) return false;
        count+=line.count;
    }
    return count<=MaxItems;
}
static_assert(sizeof(Line)==28 && sizeof(Batch)<8192,"TT mining settlement wire layout");
}
