#include "guardian_wire.h"

#include <vector>

namespace freely::client {
namespace {

thread_local ULONGLONG transfer_deadline = 0;

bool Transfer(HANDLE pipe, void* data, DWORD length, bool write) {
  if (length > 65536) return false;
  auto* bytes = static_cast<uint8_t*>(data);
  DWORD position = 0;
  while (position < length) {
    OVERLAPPED operation{};
    operation.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (operation.hEvent == nullptr) return false;
    DWORD count = 0;
    BOOL complete = write
        ? WriteFile(pipe, bytes + position, length - position, &count, &operation)
        : ReadFile(pipe, bytes + position, length - position, &count, &operation);
    if (!complete && GetLastError() == ERROR_IO_PENDING) {
      const auto now = GetTickCount64();
      const auto deadline = transfer_deadline == 0 ? now + 3000 : transfer_deadline;
      const DWORD remaining = deadline > now
          ? static_cast<DWORD>(deadline - now) : 0;
      if (WaitForSingleObject(operation.hEvent, remaining) == WAIT_OBJECT_0) {
        complete = GetOverlappedResult(pipe, &operation, &count, FALSE);
      } else {
        CancelIoEx(pipe, &operation);
        GetOverlappedResult(pipe, &operation, &count, TRUE);
        complete = FALSE;
      }
    }
    CloseHandle(operation.hEvent);
    if (!complete || count == 0) return false;
    position += count;
  }
  return true;
}

}

void GuardianDeadline(ULONGLONG deadline) { transfer_deadline = deadline; }

bool GuardianWrite(HANDLE pipe, const void* data, DWORD length) {
  return Transfer(pipe, const_cast<void*>(data), length, true);
}

bool GuardianRead(HANDLE pipe, void* data, DWORD length) {
  return Transfer(pipe, data, length, false);
}

bool GuardianWriteText(HANDLE pipe, const std::string& text) {
  if (text.size() > 65536) return false;
  const auto length = static_cast<DWORD>(text.size());
  return GuardianWrite(pipe, &length, sizeof(length)) &&
         GuardianWrite(pipe, text.data(), length);
}

bool GuardianReadText(HANDLE pipe, std::string* text) {
  DWORD length = 0;
  if (text == nullptr || !GuardianRead(pipe, &length, sizeof(length)) || length > 65536) {
    return false;
  }
  text->assign(length, '\0');
  return GuardianRead(pipe, text->data(), length);
}

bool GuardianWriteReply(HANDLE pipe, const SafeNativeReply& reply) {
  const uint32_t flags = (reply.runtime_alive ? 1U : 0U) |
                        (reply.integration_ready ? 2U : 0U) |
                        (reply.traffic_verified ? 4U : 0U) |
                        (reply.cleanup_verified ? 8U : 0U) |
                        (reply.recovery_required ? 16U : 0U);
  return GuardianWriteText(pipe, reply.state) &&
         GuardianWriteText(pipe, reply.session_id) &&
         GuardianWriteText(pipe, reply.mode) &&
         GuardianWriteText(pipe, reply.error) &&
         GuardianWrite(pipe, &flags, sizeof(flags));
}

bool GuardianReadReply(HANDLE pipe, SafeNativeReply* reply) {
  uint32_t flags = 0;
  if (reply == nullptr || !GuardianReadText(pipe, &reply->state) ||
      !GuardianReadText(pipe, &reply->session_id) ||
      !GuardianReadText(pipe, &reply->mode) ||
      !GuardianReadText(pipe, &reply->error) ||
      !GuardianRead(pipe, &flags, sizeof(flags)) || flags > 31) return false;
  reply->runtime_alive = (flags & 1) != 0;
  reply->integration_ready = (flags & 2) != 0;
  reply->traffic_verified = (flags & 4) != 0;
  reply->cleanup_verified = (flags & 8) != 0;
  reply->recovery_required = (flags & 16) != 0;
  return true;
}

}
