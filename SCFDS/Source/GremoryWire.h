#pragma once
// TT internal GameServer / TitanLinkServer wire contract. Keep both copies identical.
#include <stdint.h>
#include <stddef.h>
namespace GremoryWire {
enum { Head = 0x76, LoginTag = 0x47, PageSize = 5, BagCells = 64, BagStart = 12 };
enum Action { Grant = 1, List = 2, Claim = 3, OnlineClaim = 4, SessionReady = 5, SharedList = 6, Inspect = 7 };
enum Result { Ok, Unavailable, Missing, AlreadyQueued, NoSpace, InvalidReward, WalletFull };
#pragma pack(push,1)
struct Session { uint8_t magic; uint8_t key[16]; };
struct RewardSpec {
    uint16_t item; // FFFF for currency-only. 0 is a real sword.
    uint8_t level,opt,luck,skill,dur,excellent,ancient,joh,sockets[5];
    uint16_t days;
    uint8_t forever;
    int32_t zen,vip;
};
struct LookupRequest {
    uint8_t marker,length,head,action;
    int16_t player;
    char account[11],name[11];
    Session session;
    int32_t value,attempt; // page, exact reward ID, or zero for the first eligible Bot reward
    uint32_t windowRequestId;
    uint8_t window;
};
struct SharedEntry { int32_t id; int16_t hours; uint8_t queued; RewardSpec reward; };
struct LookupReply {
    LookupRequest request;
    uint8_t result,count,more;
    SharedEntry entries[PageSize];
};
struct SaveTag {
    Session session;
    int32_t sequence, rewardId, attempt;
    int16_t player;
    uint8_t slot, bagEnd, window;
    uint32_t windowRequestId;
    char account[11];
    char name[11]; // also identifies account-extra saves
    RewardSpec reward;
    uint8_t width,height,itemBytes[16]; // GS-native item serialization, excluding authoritative serial
    int32_t zen,vip,vipBase; // first GS-loaded VIP balance anchors account changes; zen/vip are current GS balances before applying the pending receipt
};
struct OnlineReply {
    uint8_t marker,length,head,action;
    SaveTag tag;
    char name[11];
    uint8_t result;
    uint16_t item;
    int32_t serial;
    int32_t zenAdded,vipAdded;
    uint8_t itemBytes[16];
};
struct Request {
    uint8_t marker, length, head, action;
    int16_t player;
    char account[11], name[11];
    int32_t value; // event item serial, list page, or reward ID
    uint16_t item;
    uint8_t days, slot, window, accountWide;
    uint16_t layout[BagCells]; // item origins in the base backpack; FFFF means no origin
    uint32_t windowRequestId;
};
struct Entry { int32_t id; uint16_t item; int16_t hours; uint8_t queued; };
struct Reply {
    uint8_t marker, length, head, action;
    int16_t player;
    char account[11], name[11];
    int32_t value;
    uint8_t result, count, more, window;
    Entry entries[PageSize];
    uint32_t windowRequestId;
};
#pragma pack(pop)
enum { LegacyRequestSize = offsetof(Request, windowRequestId), LegacyReplySize = offsetof(Reply, windowRequestId) };
static_assert(LegacyRequestSize == 166 && LegacyReplySize == 81, "Gremory legacy wire layout");
static_assert(sizeof(Request) == 170 && sizeof(Reply) == 85, "Gremory wire layout");
static_assert(sizeof(LookupReply)<256 && sizeof(OnlineReply)<256, "shared reward frames must fit C1");
}
