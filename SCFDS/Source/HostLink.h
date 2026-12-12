#pragma once
#include "HostWire.h"
#include <mutex>

class cJoinServer;
class cDataServer;
namespace HostLink {
std::recursive_mutex& Mutex();
bool Hosted(const char* account);
bool Lobby(cJoinServer* js,int line,const HostWire::Packet* login,int number,
    const char* account,int dbNumber,int userNumber,const char* personalId,const char* ip);
void Receive(cJoinServer* js,int line,const unsigned char* data,int bytes);
void Removed(const char* account);
void Disconnected(cJoinServer* js,int line);
bool Valid(const HostWire::Packet& packet);
bool CanSave(int serverCode,const HostWire::Packet& packet,const char* name);
void SaveDone(cDataServer* ds,int line,const HostWire::Packet& packet,bool committed);
}
