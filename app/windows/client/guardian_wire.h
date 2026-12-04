#ifndef FREELY_GUARDIAN_WIRE_H
#define FREELY_GUARDIAN_WIRE_H

#include <windows.h>

#include <cstdint>
#include <string>

#include "client_contract.h"

namespace freely::client {

void GuardianDeadline(ULONGLONG deadline);

bool GuardianWrite(HANDLE pipe, const void* data, DWORD length);
bool GuardianRead(HANDLE pipe, void* data, DWORD length);
bool GuardianWriteText(HANDLE pipe, const std::string& text);
bool GuardianReadText(HANDLE pipe, std::string* text);
bool GuardianWriteReply(HANDLE pipe, const SafeNativeReply& reply);
bool GuardianReadReply(HANDLE pipe, SafeNativeReply* reply);

}

#endif
