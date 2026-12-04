#include "tun_launcher.h"

#include <aclapi.h>
#include <bcrypt.h>
#include <shellapi.h>
#include <shlobj.h>

#include <array>
#include <chrono>
#include <memory>
#include <set>
#include <thread>
#include <utility>

namespace freely::client {
namespace {

uint64_t CreatedAt(HANDLE process) {
  FILETIME created{}, exited{}, kernel{}, user{};
  if (!GetProcessTimes(process, &created, &exited, &kernel, &user)) return 0;
  return (static_cast<uint64_t>(created.dwHighDateTime) << 32) |
         created.dwLowDateTime;
}

SafeNativeReply Failure(const std::string& error) {
  SafeNativeReply reply;
  reply.state = "failed";
  reply.mode = "tun";
  reply.error = error;
  reply.cleanup_verified = false;
  reply.recovery_required = true;
  return reply;
}

bool TrustedSid(PSID sid) {
  if (sid == nullptr || !IsValidSid(sid)) return false;
  for (const auto kind : {WinLocalSystemSid, WinBuiltinAdministratorsSid}) {
    std::array<BYTE, SECURITY_MAX_SID_SIZE> candidate{};
    DWORD size = static_cast<DWORD>(candidate.size());
    if (CreateWellKnownSid(kind, nullptr, candidate.data(), &size) &&
        EqualSid(sid, candidate.data())) return true;
  }
  std::array<BYTE, SECURITY_MAX_SID_SIZE> installer{};
  std::array<wchar_t, 256> domain{};
  DWORD size = static_cast<DWORD>(installer.size());
  DWORD domain_size = static_cast<DWORD>(domain.size());
  SID_NAME_USE use{};
  return LookupAccountNameW(nullptr, L"NT SERVICE\\TrustedInstaller",
                            installer.data(), &size, domain.data(),
                            &domain_size, &use) && EqualSid(sid, installer.data());
}

bool ProtectedHandle(HANDLE handle) {
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  PSID owner = nullptr;
  PACL acl = nullptr;
  if (GetSecurityInfo(handle, SE_FILE_OBJECT,
                      OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                      &owner, nullptr, &acl, nullptr, &descriptor) != ERROR_SUCCESS) {
    return false;
  }
  bool valid = TrustedSid(owner) && acl != nullptr;
  constexpr DWORD writable = GENERIC_ALL | GENERIC_WRITE | WRITE_DAC |
      WRITE_OWNER | DELETE | FILE_WRITE_DATA | FILE_APPEND_DATA |
      FILE_WRITE_EA | FILE_WRITE_ATTRIBUTES | FILE_DELETE_CHILD;
  for (DWORD i = 0; valid && i < acl->AceCount; ++i) {
    void* raw = nullptr;
    if (!GetAce(acl, i, &raw)) { valid = false; break; }
    const auto* header = static_cast<ACE_HEADER*>(raw);
    if ((header->AceFlags & INHERIT_ONLY_ACE) != 0) continue;
    if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
      const auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
      if ((ace->Mask & writable) != 0 &&
          !TrustedSid(const_cast<DWORD*>(&ace->SidStart))) valid = false;
    } else if (header->AceType != ACCESS_DENIED_ACE_TYPE) {
      valid = false;
    }
  }
  LocalFree(descriptor);
  return valid;
}

bool LockPath(const std::wstring& path, bool directory,
               std::vector<HANDLE>* handles) {
  const HANDLE handle = CreateFileW(path.c_str(), READ_CONTROL | FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ, nullptr, OPEN_EXISTING,
      FILE_FLAG_OPEN_REPARSE_POINT | (directory ? FILE_FLAG_BACKUP_SEMANTICS : 0),
      nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;
  FILE_ATTRIBUTE_TAG_INFO info{};
  const bool valid = GetFileInformationByHandleEx(handle, FileAttributeTagInfo,
      &info, sizeof(info)) && (info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0 &&
      (((info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) == directory) &&
      ProtectedHandle(handle);
  if (!valid) { CloseHandle(handle); return false; }
  handles->push_back(handle);
  return true;
}

std::string Quoted(const std::string& value) {
  std::string result = "\"";
  for (const auto character : value) {
    const auto byte = static_cast<unsigned char>(character);
    if (character == '"' || character == '\\') {
      result.push_back('\\');
      result.push_back(character);
    } else if (byte < 0x20) {
      const char* digits = "0123456789abcdef";
      result += "\\u00";
      result.push_back(digits[byte >> 4]);
      result.push_back(digits[byte & 15]);
    } else {
      result.push_back(character);
    }
  }
  result.push_back('"');
  return result;
}

bool Transfer(HANDLE pipe, void* buffer, DWORD length, bool write,
                uint64_t deadline) {
  auto* bytes = static_cast<BYTE*>(buffer);
  DWORD position = 0;
  while (position < length) {
    const auto now = GetTickCount64();
    if (now >= deadline) return false;
    OVERLAPPED overlapped{};
    overlapped.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (overlapped.hEvent == nullptr) return false;
    DWORD count = 0;
    BOOL complete = write
        ? WriteFile(pipe, bytes + position, length - position, &count, &overlapped)
        : ReadFile(pipe, bytes + position, length - position, &count, &overlapped);
    if (!complete && GetLastError() == ERROR_IO_PENDING) {
      const auto remaining = static_cast<DWORD>(deadline - now);
      if (WaitForSingleObject(overlapped.hEvent, remaining) == WAIT_OBJECT_0) {
        complete = GetOverlappedResult(pipe, &overlapped, &count, FALSE);
      } else {
        CancelIoEx(pipe, &overlapped);
        GetOverlappedResult(pipe, &overlapped, &count, TRUE);
        complete = FALSE;
      }
    }
    CloseHandle(overlapped.hEvent);
    if (!complete || count == 0) return false;
    position += count;
  }
  return true;
}

bool ReadReply(const std::string& text, SafeNativeReply* reply) {
  JsonValue value;
  const std::set<std::string> fields = {"state", "sessionId", "mode", "error",
      "runtimeAlive", "integrationReady", "trafficVerified", "cleanupVerified",
      "recoveryRequired"};
  if (!ParseJson(text, &value) || value.kind != JsonKind::object ||
      value.object.size() != fields.size()) return false;
  for (const auto& field : value.object) if (fields.count(field.first) == 0) return false;
  for (const auto* key : {"state", "sessionId", "mode", "error"}) {
    if (value.Get(key)->kind != JsonKind::string) return false;
  }
  for (const auto* key : {"runtimeAlive", "integrationReady", "trafficVerified",
                          "cleanupVerified", "recoveryRequired"}) {
    if (value.Get(key)->kind != JsonKind::boolean) return false;
  }
  const auto state = value.Get("state")->string;
  const std::set<std::string> states = {"disconnected", "connecting", "connected",
                                      "disconnecting", "failed"};
  const auto session = value.Get("sessionId")->string;
  const auto mode = value.Get("mode")->string;
  const auto error = value.Get("error")->string;
  const std::set<std::string> errors = {"", "invalidProfile", "unsupportedProfile",
      "outboundBuild", "configValidation", "runtimeMissing", "runtimeIntegrity",
      "runtimeVersion", "runtimeStartup", "runtimeExited", "tunInitialization",
      "routing", "dnsProtection", "leakProtection", "proxySetup", "connectivity",
      "permissionDenied", "storage", "previousSession", "recoveryFailed",
      "conflict", "busy", "cancelled", "unsupportedPlatform"};
  if (states.count(state) == 0 || errors.count(error) == 0 ||
      (!session.empty() && !IsSessionId(session)) ||
      (!mode.empty() && mode != "tun") ||
      (state == "connected" && (!error.empty() || !IsSessionId(session) || mode != "tun"))) {
    return false;
  }
  reply->state = state;
  reply->session_id = session;
  reply->mode = mode;
  reply->error = error;
  reply->runtime_alive = value.Get("runtimeAlive")->boolean;
  reply->integration_ready = value.Get("integrationReady")->boolean;
  reply->traffic_verified = value.Get("trafficVerified")->boolean;
  reply->cleanup_verified = value.Get("cleanupVerified")->boolean;
  reply->recovery_required = value.Get("recoveryRequired")->boolean;
  return true;
}

bool NoRecoveryMarker() {
  PWSTR folder = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_ProgramData, KF_FLAG_DEFAULT,
                                 nullptr, &folder))) return false;
  const std::wstring program_data(folder);
  CoTaskMemFree(folder);
  const auto attributes = GetFileAttributesW(program_data.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return false;
  const auto freely = program_data + L"\\Freely";
  const auto client = freely + L"\\client";
  std::vector<HANDLE> handles;
  bool clean = true;
  for (const auto& directory : {freely, client}) {
    if (GetFileAttributesW(directory.c_str()) == INVALID_FILE_ATTRIBUTES) {
      const auto error = GetLastError();
      clean = error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
      for (const auto handle : handles) CloseHandle(handle);
      return clean;
    }
    if (!LockPath(directory, true, &handles)) { clean = false; break; }
  }
  if (clean) {
    for (const auto& marker : {L"\\tun.session", L"\\tun.session.new"}) {
      if (GetFileAttributesW((client + marker).c_str()) != INVALID_FILE_ATTRIBUTES) {
        clean = false;
        break;
      }
      const auto error = GetLastError();
      if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND) {
        clean = false;
        break;
      }
    }
  }
  for (const auto handle : handles) CloseHandle(handle);
  return clean;
}

struct ElevationResult {
  std::mutex mutex;
  HANDLE process = nullptr;
  bool finished = false;
  ~ElevationResult() { if (process != nullptr) CloseHandle(process); }
};

struct ProcessSnapshot {
  HANDLE handle = nullptr;
  DWORD id = 0;
  uint64_t created = 0;
  std::wstring pipe;
  std::wstring image;
  ~ProcessSnapshot() { if (handle != nullptr) CloseHandle(handle); }
};

HANDLE Elevate(const std::wstring& helper, const std::wstring& arguments,
                const std::wstring& directory, const std::atomic_bool& cancelled,
                bool observe_cancel) {
  auto result = std::make_shared<ElevationResult>();
  std::thread([result, helper, arguments, directory] {
    const auto initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    SHELLEXECUTEINFOW execute{};
    execute.cbSize = sizeof(execute);
    execute.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
    execute.lpVerb = L"runas";
    execute.lpFile = helper.c_str();
    execute.lpParameters = arguments.c_str();
    execute.lpDirectory = directory.c_str();
    execute.nShow = SW_HIDE;
    ShellExecuteExW(&execute);
    {
      std::lock_guard<std::mutex> lock(result->mutex);
      result->process = execute.hProcess;
      result->finished = true;
    }
    if (SUCCEEDED(initialized)) CoUninitialize();
  }).detach();
  const auto deadline = GetTickCount64() + 24000;
  while (GetTickCount64() < deadline && !(observe_cancel && cancelled.load())) {
    {
      std::lock_guard<std::mutex> lock(result->mutex);
      if (result->finished) {
        const auto process = result->process;
        result->process = nullptr;
        return process;
      }
    }
    Sleep(20);
  }
  return nullptr;
}

}

TunLauncher::TunLauncher() = default;
TunLauncher::~TunLauncher() { Cancel(); Close(); }

void TunLauncher::Close() {
  if (process_ != nullptr) CloseHandle(process_);
  process_ = nullptr;
  process_id_ = 0;
  process_created_ = 0;
  pipe_name_.clear();
  for (const auto handle : trusted_handles_) CloseHandle(handle);
  trusted_handles_.clear();
}

bool TunLauncher::EnsureStarted(bool observe_cancel) {
  std::unique_lock<std::timed_mutex> lock(startup_mutex_, std::defer_lock);
  if (!lock.try_lock_for(std::chrono::seconds(1))) return false;
  if (process_ != nullptr && WaitForSingleObject(process_, 0) == WAIT_TIMEOUT) return true;
  Close();
  PWSTR folder = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_ProgramFiles, KF_FLAG_DEFAULT,
                                 nullptr, &folder))) return false;
  const std::wstring root(folder);
  CoTaskMemFree(folder);
  const auto freely = root + L"\\Freely";
  const auto client = freely + L"\\client";
  helper_path_ = client + L"\\freely_tun_helper.exe";
  if (!LockPath(root, true, &trusted_handles_) ||
      !LockPath(freely, true, &trusted_handles_) ||
      !LockPath(client, true, &trusted_handles_) ||
      !LockPath(helper_path_, false, &trusted_handles_)) { Close(); return false; }
  std::array<BYTE, 16> nonce{};
  if (BCryptGenRandom(nullptr, nonce.data(), static_cast<ULONG>(nonce.size()),
                      BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) { Close(); return false; }
  std::wstring token;
  const wchar_t* digits = L"0123456789abcdef";
  for (const auto byte : nonce) {
    token.push_back(digits[byte >> 4]);
    token.push_back(digits[byte & 15]);
  }
  pipe_name_ = L"\\\\.\\pipe\\FreelyTun-" + token;
  const auto created = CreatedAt(GetCurrentProcess());
  if (created == 0) { Close(); return false; }
  const auto arguments = L"--pipe FreelyTun-" + token + L" --parent-pid " +
      std::to_wstring(GetCurrentProcessId()) + L" --parent-created " + std::to_wstring(created);
  process_ = Elevate(helper_path_, arguments, client, cancelled_, observe_cancel);
  if (process_ == nullptr) { Close(); return false; }
  process_id_ = GetProcessId(process_);
  process_created_ = CreatedAt(process_);
  if (process_id_ == 0 || process_created_ == 0) { Close(); return false; }
  return true;
}

SafeNativeReply TunLauncher::Exchange(const std::string& operation,
                                       const ConnectRequest* request) {
  const uint64_t deadline = GetTickCount64() + (operation == "status" ? 3000 : 25000);
  if (operation == "connect" || operation == "recover") {
    if (!EnsureStarted(operation == "connect")) return Failure("permissionDenied");
  } else {
    std::unique_lock<std::timed_mutex> lock(startup_mutex_, std::defer_lock);
    if (!lock.try_lock_for(std::chrono::seconds(1))) return Failure("recoveryFailed");
    if (process_ == nullptr || WaitForSingleObject(process_, 0) != WAIT_TIMEOUT) {
      if (operation == "disconnect" && NoRecoveryMarker()) return SafeNativeReply{};
      return Failure("runtimeExited");
    }
  }
  if (operation == "connect" && cancelled_.load()) return Failure("cancelled");
  ProcessSnapshot process;
  {
    std::unique_lock<std::timed_mutex> lock(startup_mutex_, std::defer_lock);
    if (!lock.try_lock_for(std::chrono::seconds(1)) || process_ == nullptr ||
        !DuplicateHandle(GetCurrentProcess(), process_, GetCurrentProcess(),
                          &process.handle, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
      return Failure("recoveryFailed");
    }
    process.id = process_id_;
    process.created = process_created_;
    process.pipe = pipe_name_;
    process.image = helper_path_;
  }
  HANDLE pipe = INVALID_HANDLE_VALUE;
  while (GetTickCount64() < deadline) {
    pipe = CreateFileW(process.pipe.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
        nullptr, OPEN_EXISTING, FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT |
        SECURITY_IDENTIFICATION, nullptr);
    if (pipe != INVALID_HANDLE_VALUE) break;
    const auto error = GetLastError();
    if (WaitForSingleObject(process.handle, 0) != WAIT_TIMEOUT) break;
    if (error != ERROR_PIPE_BUSY && error != ERROR_FILE_NOT_FOUND) break;
    Sleep(25);
  }
  if (pipe == INVALID_HANDLE_VALUE) return Failure("recoveryFailed");
  ULONG server_pid = 0;
  HANDLE token = nullptr;
  TOKEN_ELEVATION elevation{};
  DWORD returned = 0;
  std::array<wchar_t, 32768> image{};
  DWORD image_size = static_cast<DWORD>(image.size());
  const bool authenticated = GetNamedPipeServerProcessId(pipe, &server_pid) &&
      server_pid == process.id && CreatedAt(process.handle) == process.created &&
      QueryFullProcessImageNameW(process.handle, 0, image.data(), &image_size) &&
      _wcsicmp(std::wstring(image.data(), image_size).c_str(), process.image.c_str()) == 0 &&
      OpenProcessToken(process.handle, TOKEN_QUERY, &token) &&
      GetTokenInformation(token, TokenElevation, &elevation, sizeof(elevation), &returned) &&
      elevation.TokenIsElevated != 0;
  if (token != nullptr) CloseHandle(token);
  if (!authenticated) { CloseHandle(pipe); return Failure("permissionDenied"); }
  std::string input = "{\"version\":1,\"operation\":" + Quoted(operation) +
      ",\"generation\":" + std::to_string(generation_.load());
  if (request != nullptr) {
    input += ",\"deadlineTickMs\":" + std::to_string(deadline) +
        ",\"request\":{\"sessionId\":" + Quoted(request->session_id) +
        ",\"mode\":\"tun\",\"configuration\":" + Quoted(request->configuration) +
        ",\"proxyPort\":" + std::to_string(request->proxy_port) + "}";
  }
  input += "}";
  DWORD length = static_cast<DWORD>(input.size());
  bool exchanged = length > 0 && length <= 65536 &&
      Transfer(pipe, &length, sizeof(length), true, deadline) &&
      Transfer(pipe, input.data(), length, true, deadline) &&
      Transfer(pipe, &length, sizeof(length), false, deadline) && length > 0 && length <= 65536;
  std::string output;
  if (exchanged) {
    output.resize(length);
    exchanged = Transfer(pipe, output.data(), length, false, deadline);
  }
  CloseHandle(pipe);
  SecureZeroMemory(input.data(), input.size());
  SafeNativeReply reply;
  if (!exchanged || !ReadReply(output, &reply)) return Failure("recoveryFailed");
  return reply;
}

SafeNativeReply TunLauncher::Recover() {
  if (NoRecoveryMarker()) return SafeNativeReply{};
  return Exchange("recover", nullptr);
}

SafeNativeReply TunLauncher::Connect(const ConnectRequest& request,
                                      const std::atomic_bool& cancelled) {
  if (request.mode != "tun" || !ValidateConnectRequest(request)) return Failure("outboundBuild");
  if (cancelled.load()) return Failure("cancelled");
  cancelled_.store(false);
  generation_.fetch_add(1);
  const auto reply = Exchange("connect", &request);
  if (cancelled.load() || cancelled_.load()) {
    auto cleanup = Exchange("disconnect", nullptr);
    cleanup.state = "failed";
    cleanup.error = "cancelled";
    return cleanup;
  }
  return reply;
}

SafeNativeReply TunLauncher::Status() { return Exchange("status", nullptr); }
SafeNativeReply TunLauncher::Disconnect() { Cancel(); return Exchange("disconnect", nullptr); }
void TunLauncher::Cancel() { cancelled_.store(true); }

}
