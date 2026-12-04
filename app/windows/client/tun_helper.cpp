#include <winsock2.h>
#include <windows.h>
#include <sddl.h>
#include <aclapi.h>
#include <shlobj.h>

#include <atomic>
#include <cstdint>
#include <limits>
#include <mutex>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "tun_contract.h"
#include "tun_journal.h"
#include "tun_runtime.h"

namespace freely::client {
namespace {

uint64_t Created(HANDLE process) {
  FILETIME created{}, exit{}, kernel{}, user{};
  if (!GetProcessTimes(process, &created, &exit, &kernel, &user)) return 0;
  return (static_cast<uint64_t>(created.dwHighDateTime) << 32) | created.dwLowDateTime;
}

bool Decimal(const wchar_t* input, uint64_t* value) {
  if (input == nullptr || *input == 0) return false;
  *value = 0;
  for (const wchar_t* character = input; *character != 0; ++character) {
    if (*character < L'0' || *character > L'9' ||
        *value > (std::numeric_limits<uint64_t>::max() - static_cast<uint64_t>(*character - L'0')) / 10) return false;
    *value = *value * 10 + static_cast<uint64_t>(*character - L'0');
  }
  return *value != 0;
}

std::wstring Known(REFKNOWNFOLDERID id) {
  PWSTR path = nullptr;
  if (SHGetKnownFolderPath(id, KF_FLAG_DEFAULT, nullptr, &path) != S_OK) return {};
  std::wstring result(path);
  CoTaskMemFree(path);
  return result;
}

bool ParentSid(HANDLE parent, std::wstring* sid, DWORD* session) {
  HANDLE token = nullptr;
  if (!OpenProcessToken(parent, TOKEN_QUERY, &token)) return false;
  DWORD size = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::vector<uint8_t> bytes(size);
  bool valid = size != 0 && size <= 65536 && GetTokenInformation(token, TokenUser, bytes.data(), size, &size);
  LPWSTR text = nullptr;
  if (valid) valid = ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(bytes.data())->User.Sid, &text) != FALSE;
  if (valid) { *sid = text; LocalFree(text); }
  size = sizeof(*session);
  valid = valid && GetTokenInformation(token, TokenSessionId, session, size, &size);
  CloseHandle(token);
  return valid;
}

bool Administrator() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
  TOKEN_ELEVATION elevation{};
  DWORD size = 0;
  const bool elevated = GetTokenInformation(token, TokenElevation, &elevation, sizeof(elevation), &size) && elevation.TokenIsElevated != 0;
  CloseHandle(token);
  BYTE bytes[SECURITY_MAX_SID_SIZE]{};
  DWORD count = sizeof(bytes);
  BOOL member = FALSE;
  return elevated && CreateWellKnownSid(WinBuiltinAdministratorsSid, nullptr, bytes, &count) &&
      CheckTokenMembership(nullptr, bytes, &member) && member;
}

bool MutexIdentity(HANDLE mutex, const std::wstring& initiating_sid) {
  PSID owner = nullptr; PACL acl = nullptr; PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (GetSecurityInfo(mutex, SE_KERNEL_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
      &owner, nullptr, &acl, nullptr, &descriptor) != ERROR_SUCCESS) return false;
  PSID caller = nullptr;
  bool valid = ConvertStringSidToSidW(initiating_sid.c_str(), &caller) && owner != nullptr &&
      (IsWellKnownSid(owner, WinLocalSystemSid) || IsWellKnownSid(owner, WinBuiltinAdministratorsSid) || EqualSid(owner, caller)) &&
      acl != nullptr && acl->AceCount == 3;
  bool system = false; bool administrator = false; bool authenticated = false;
  for (DWORD index = 0; valid && index < acl->AceCount; ++index) {
    void* raw = nullptr;
    if (!GetAce(acl, index, &raw)) { valid = false; break; }
    const auto* header = static_cast<ACE_HEADER*>(raw);
    if (header->AceType != ACCESS_ALLOWED_ACE_TYPE || header->AceFlags != 0) { valid = false; break; }
    const auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
    auto* sid = const_cast<DWORD*>(&ace->SidStart);
    if (IsWellKnownSid(sid, WinLocalSystemSid) && !system && ace->Mask == 0x001f0001) system = true;
    else if (IsWellKnownSid(sid, WinBuiltinAdministratorsSid) && !administrator && ace->Mask == 0x001f0001) administrator = true;
    else if (IsWellKnownSid(sid, WinAuthenticatedUserSid) && !authenticated && ace->Mask == 0x00100001) authenticated = true;
    else valid = false;
  }
  if (caller != nullptr) LocalFree(caller);
  LocalFree(descriptor);
  return valid && system && administrator && authenticated;
}

HANDLE OpenOwnership(const std::wstring& sid) {
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"O:BAG:BAD:P(A;;0x001f0001;;;SY)(A;;0x001f0001;;;BA)(A;;0x00100001;;;AU)",
      SDDL_REVISION_1, &descriptor, nullptr)) return nullptr;
  SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
  HANDLE mutex = CreateMutexExW(&attributes, kClientOwnershipMutexName, 0, SYNCHRONIZE | MUTEX_MODIFY_STATE | READ_CONTROL);
  LocalFree(descriptor);
  if (mutex != nullptr && !MutexIdentity(mutex, sid)) { CloseHandle(mutex); mutex = nullptr; }
  return mutex;
}

bool LockTrusted(const std::wstring& path, std::vector<HANDLE>* locks) {
  if (!IsProtectedTunPath(path, false)) return false;
  std::wstring current(path);
  for (;;) {
    const DWORD attributes = GetFileAttributesW(current.c_str());
    HANDLE handle = CreateFileW(current.c_str(), READ_CONTROL | FILE_READ_ATTRIBUTES, FILE_SHARE_READ,
        nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT |
        ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ? FILE_FLAG_BACKUP_SEMANTICS : 0), nullptr);
    if (handle == INVALID_HANDLE_VALUE) return false;
    FILE_ATTRIBUTE_TAG_INFO info{};
    if (!GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &info, sizeof(info)) ||
        (info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || !IsProtectedTunPath(current, false)) {
      CloseHandle(handle); return false;
    }
    locks->push_back(handle);
    const auto separator = current.find_last_of(L'\\');
    if (separator == std::wstring::npos || separator <= 2) break;
    current.resize(separator);
  }
  return true;
}

bool Transfer(HANDLE pipe, void* bytes, DWORD length, bool write, DWORD timeout) {
  OVERLAPPED overlapped{};
  overlapped.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (overlapped.hEvent == nullptr) return false;
  DWORD count = 0;
  BOOL success = write ? WriteFile(pipe, bytes, length, &count, &overlapped) : ReadFile(pipe, bytes, length, &count, &overlapped);
  if (!success && GetLastError() == ERROR_IO_PENDING) {
    if (WaitForSingleObject(overlapped.hEvent, timeout) == WAIT_OBJECT_0)
      success = GetOverlappedResult(pipe, &overlapped, &count, FALSE);
    else {
      CancelIoEx(pipe, &overlapped);
      GetOverlappedResult(pipe, &overlapped, &count, TRUE);
    }
  }
  CloseHandle(overlapped.hEvent);
  return success && count == length;
}

void Serve(HANDLE pipe, HANDLE parent, DWORD parent_id, uint64_t parent_created,
           DWORD parent_session, TunRuntime* runtime, std::atomic_bool* parent_dead, std::atomic_uint64_t* cancelled_generation) {
  ULONG peer = 0; ULONG session = 0;
  uint32_t length = 0;
  if (!GetNamedPipeClientProcessId(pipe, &peer) || peer != parent_id || Created(parent) != parent_created ||
      WaitForSingleObject(parent, 0) != WAIT_TIMEOUT || !GetNamedPipeClientSessionId(pipe, &session) ||
      session != parent_session || !Transfer(pipe, &length, sizeof(length), false, 2000) || length == 0 || length > 65536) {
    DisconnectNamedPipe(pipe); CloseHandle(pipe); return;
  }
  std::string body(length, '\0');
  TunCommand command;
  SafeNativeReply reply;
  if (!Transfer(pipe, body.data(), length, false, 2000) || !ParseTunCommand(body, &command)) {
    reply = runtime->Status();
    reply.state = "failed"; reply.mode = "tun"; reply.error = "configValidation";
  } else if (command.operation == TunOperation::connect) {
    reply = runtime->Connect(command.request, command.generation, command.deadline_tick_ms, [parent_dead, cancelled_generation, pipe, generation = command.generation] {
      DWORD available = 0;
      return parent_dead->load() || cancelled_generation->load() >= generation ||
          !PeekNamedPipe(pipe, nullptr, 0, nullptr, &available, nullptr);
    });
  } else if (command.operation == TunOperation::disconnect) {
    uint64_t previous = cancelled_generation->load();
    while (previous < command.generation && !cancelled_generation->compare_exchange_weak(previous, command.generation)) {}
    reply = runtime->Disconnect(command.generation);
  } else if (command.operation == TunOperation::recover) {
    reply = runtime->Recover();
  } else reply = runtime->Status();
  SecureZeroMemory(body.data(), body.size());
  std::string encoded = EncodeTunReply(reply);
  length = static_cast<uint32_t>(encoded.size());
  if (Transfer(pipe, &length, sizeof(length), true, 2000)) Transfer(pipe, encoded.data(), length, true, 2000);
  DisconnectNamedPipe(pipe); CloseHandle(pipe);
}

}
}

int wmain(int argc, wchar_t** argv) {
  using namespace freely::client;
  if (argc != 7 || std::wstring(argv[1]) != L"--pipe" || std::wstring(argv[3]) != L"--parent-pid" ||
      std::wstring(argv[5]) != L"--parent-created" || !Administrator()) return 1;
  const std::wstring supplied(argv[2]);
  if (supplied.size() != 42 || supplied.rfind(L"FreelyTun-", 0) != 0) return 1;
  for (size_t index = 10; index < supplied.size(); ++index)
    if ((supplied[index] < L'0' || supplied[index] > L'9') && (supplied[index] < L'a' || supplied[index] > L'f')) return 1;
  uint64_t parent_id = 0; uint64_t parent_created = 0;
  if (!Decimal(argv[4], &parent_id) || parent_id > MAXDWORD || !Decimal(argv[6], &parent_created)) return 1;
  HANDLE parent = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, static_cast<DWORD>(parent_id));
  if (parent == nullptr || Created(parent) != parent_created) { if (parent != nullptr) CloseHandle(parent); return 1; }
  std::wstring sid;
  DWORD parent_session = 0;
  if (!ParentSid(parent, &sid, &parent_session)) { CloseHandle(parent); return 1; }
  const std::wstring package = Known(FOLDERID_ProgramFiles) + L"\\Freely\\client";
  wchar_t module[32760]{};
  const DWORD count = GetModuleFileNameW(nullptr, module, 32760);
  std::vector<HANDLE> locks;
  if (count == 0 || count >= 32760 || _wcsicmp(module, (package + L"\\freely_tun_helper.exe").c_str()) != 0 ||
      !LockTrusted(module, &locks)) {
    for (HANDLE lock : locks) CloseHandle(lock);
    CloseHandle(parent); return 1;
  }
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  const std::wstring sddl = L"O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;" + sid + L")";
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) {
    for (HANDLE lock : locks) CloseHandle(lock);
    CloseHandle(parent); return 1;
  }
  SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
  std::atomic_bool parent_dead{false};
  std::atomic_uint64_t cancelled_generation{0};
  auto runtime = std::make_unique<TunRuntime>(sid, package, Known(FOLDERID_ProgramData) + L"\\Freely\\client", [sid] { return OpenOwnership(sid); });
  std::thread monitor([&] {
    while (!parent_dead.load() && WaitForSingleObject(parent, 500) == WAIT_TIMEOUT) runtime->Monitor();
    parent_dead.store(true);
    runtime->Disconnect();
  });
  struct Worker { std::shared_ptr<std::atomic_bool> done; std::thread thread; };
  std::vector<Worker> workers;
  const std::wstring pipe_name = L"\\\\.\\pipe\\" + supplied;
  bool first = true;
  uint64_t idle_since = GetTickCount64();
  while (WaitForSingleObject(parent, 0) == WAIT_TIMEOUT) {
    HANDLE pipe = CreateNamedPipeW(pipe_name.c_str(), PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED |
        (first ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0), PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT |
        PIPE_REJECT_REMOTE_CLIENTS, 8, 65536, 65536, 2000, &attributes);
    first = false;
    if (pipe == INVALID_HANDLE_VALUE) break;
    OVERLAPPED connected{};
    connected.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (connected.hEvent == nullptr) { CloseHandle(pipe); break; }
    BOOL ready = ConnectNamedPipe(pipe, &connected);
    const DWORD error = ready ? ERROR_SUCCESS : GetLastError();
    if (error == ERROR_IO_PENDING) {
      HANDLE waits[] = {connected.hEvent, parent};
      DWORD wait = WAIT_TIMEOUT;
      while ((wait = WaitForMultipleObjects(2, waits, FALSE, 500)) == WAIT_TIMEOUT) {
        const auto state = runtime->Status();
        bool active = state.state == "connected" || state.state == "connecting";
        for (const auto& worker : workers) active = active || !worker.done->load();
        if (active) idle_since = GetTickCount64();
        if (!active && GetTickCount64() - idle_since >= 5000) break;
      }
      DWORD transferred = 0;
      if (wait == WAIT_OBJECT_0) ready = GetOverlappedResult(pipe, &connected, &transferred, FALSE);
      else { CancelIoEx(pipe, &connected); GetOverlappedResult(pipe, &connected, &transferred, TRUE); }
    } else if (error == ERROR_PIPE_CONNECTED) ready = TRUE;
    CloseHandle(connected.hEvent);
    if (!ready) { CloseHandle(pipe); break; }
    idle_since = GetTickCount64();
    for (auto iterator = workers.begin(); iterator != workers.end();) {
      if (iterator->done->load()) { iterator->thread.join(); iterator = workers.erase(iterator); }
      else ++iterator;
    }
    if (workers.size() >= 8) { DisconnectNamedPipe(pipe); CloseHandle(pipe); continue; }
    auto done = std::make_shared<std::atomic_bool>(false);
    workers.push_back({done, std::thread([&, pipe, done] {
      Serve(pipe, parent, static_cast<DWORD>(parent_id), parent_created, parent_session,
            runtime.get(), &parent_dead, &cancelled_generation);
      done->store(true);
    })});
  }
  parent_dead.store(true);
  runtime->Disconnect();
  monitor.join();
  for (auto& worker : workers) worker.thread.join();
  runtime.reset();
  LocalFree(descriptor);
  for (HANDLE lock : locks) CloseHandle(lock);
  CloseHandle(parent);
  return 0;
}
