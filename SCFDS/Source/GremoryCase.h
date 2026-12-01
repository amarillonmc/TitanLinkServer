#pragma once
#include "GremoryWire.h"
class cDataServer;
namespace GremoryData {
enum WriteResult { Failed, Ignored, Written };
WriteResult AccountExtra(cDataServer* server,const char* account,const GremoryWire::SaveTag* tag,int& vip);
void Open(cDataServer* server,int connection,int player,const char* account,const char* encodedName,const GremoryWire::Session& session);
void LegacySelection(cDataServer* server,const char* account,const char* encodedName);
const GremoryWire::SaveTag* Tag(const unsigned char* packet,int length,int baseSize);
WriteResult Write(cDataServer* server,const char* name,const unsigned char* bag,int size,bool full,
    const GremoryWire::SaveTag* tag,GremoryWire::OnlineReply& ack);
void Ack(cDataServer* server,int connection,const GremoryWire::OnlineReply& ack,bool committed);
void Receive(cDataServer* server, int connection, const unsigned char* packet, int length);
void Deliver(cDataServer* server, const char* account, const char* encodedName);
}
