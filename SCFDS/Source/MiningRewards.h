#pragma once
#include "MiningWire.h"
class cDataServer;
namespace MiningData {
MiningWire::Status Store(cDataServer* server,const MiningWire::Batch& batch,int length);
void Receive(cDataServer* server,int connection,const unsigned char* packet,int length);
}
