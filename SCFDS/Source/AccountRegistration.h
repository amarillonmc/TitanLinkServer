#pragma once

// TT native registration. Keep this wire layout identical in GameServer and TitanLinkServer.
#pragma pack(push, 1)
struct TTRegistrationFields {
    char account[11];
    char password[11];
    char email[51];
    char deletionPin[8];
};

struct TTRegisterAtJoin {
    unsigned char type, size, head;
    unsigned short index;
    unsigned long requestId;
    char ip[16];
    TTRegistrationFields fields;
};

struct TTRegisterJoinResult {
    unsigned char type, size, head;
    unsigned short index;
    unsigned long requestId;
    unsigned char result;
};
#pragma pack(pop)

enum TTRegistrationCode {
    TTRegisterUnavailable = 0, TTRegisterCreated, TTRegisterDuplicate,
    TTRegisterDisabled, TTRegisterInvalid, TTRegisterThrottled
};

enum TTRegistrationProtocol {
    TTRegisterClient = 0xE0, TTRegisterClientCapability = 0xE1,
    TTRegisterLink = 0xB4, TTRegisterLinkCapability = 0xB5
};

static_assert(sizeof(TTRegisterAtJoin) == 106 && sizeof(TTRegisterJoinResult) == 10, "TT registration protocol layout");

class cJoinServer;
void TTRegistrationOnRequest(cJoinServer* server, int connection, TTRegisterAtJoin& request);
