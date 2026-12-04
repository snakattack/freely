#include "proxy_guardian.h"

#include <aclapi.h>
#include <bcrypt.h>
#include <sddl.h>

#include <array>
#include <algorithm>
#include <memory>
#include <vector>

#include "guardian_wire.h"
#include "owned_core.h"
#include "proxy_journal.h"
#include "proxy_settings.h"

namespace freely::client {
namespace {

constexpr uint32_t kRecover = 1;
constexpr uint32_t kConnect = 2;
constexpr uint32_t kStatus = 3;
constexpr uint32_t kDisconnect = 4;

SafeNativeReply Failure(const std::string& error, bool recovery = false) {
  SafeNativeReply reply;
  reply.state = "failed";
  reply.error = error;
  reply.cleanup_verified = !recovery;
  reply.recovery_required = recovery;
  return reply;
}

std::wstring ExecutableDirectory() {
  std::array<wchar_t, 32768> buffer{};
  const DWORD length = GetModuleFileNameW(nullptr, buffer.data(),
                                         static_cast<DWORD>(buffer.size()));
  if (length == 0 || length >= buffer.size()) return {};
  std::wstring path(buffer.data(), length);
  const auto separator = path.find_last_of(L'\\');
  return separator == std::wstring::npos ? L"" : path.substr(0, separator);
}

bool ParentPeer(HANDLE pipe, DWORD parent_pid, uint64_t parent_created) {
  ULONG process_id = 0;
  DWORD own_session = 0;
  DWORD parent_session = 0;
  if (!GetNamedPipeServerProcessId(pipe, &process_id) || process_id != parent_pid ||
      !ProcessIdToSessionId(GetCurrentProcessId(), &own_session) ||
      !ProcessIdToSessionId(parent_pid, &parent_session) || own_session != parent_session) {
    return false;
  }
  HANDLE parent = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parent_pid);
  FILETIME creation{}, exit{}, kernel{}, user{};
  std::array<wchar_t, 32768> image{};
  DWORD image_length = static_cast<DWORD>(image.size());
  const bool identity = parent != nullptr &&
      GetProcessTimes(parent, &creation, &exit, &kernel, &user) &&
      ((static_cast<uint64_t>(creation.dwHighDateTime) << 32) |
        creation.dwLowDateTime) == parent_created &&
      QueryFullProcessImageNameW(parent, 0, image.data(), &image_length) &&
      _wcsicmp(image.data(), (ExecutableDirectory() + L"\\freely.exe").c_str()) == 0;
  HANDLE token = nullptr;
  if (!identity || !OpenProcessToken(parent, TOKEN_QUERY, &token)) {
    if (parent != nullptr) CloseHandle(parent);
    return false;
  }
  CloseHandle(parent);
  DWORD size = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::vector<uint8_t> bytes(size);
  const bool queried = size > 0 && size < 65536 &&
      GetTokenInformation(token, TokenUser, bytes.data(), size, &size) != FALSE;
  CloseHandle(token);
  if (!queried) return false;
  std::wstring sid;
  if (!ClientUserSid(&sid)) return false;
  PSID own_sid = nullptr;
  if (!ConvertStringSidToSidW(sid.c_str(), &own_sid)) return false;
  const bool same = EqualSid(reinterpret_cast<TOKEN_USER*>(bytes.data())->User.Sid,
                              own_sid) != FALSE;
  LocalFree(own_sid);
  return same;
}

bool DirectoryIdentity(const std::wstring& path, ProxyJournal* journal, bool capture) {
  HANDLE handle = CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES | (capture ? 0 : DELETE),
                              FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
                              FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                              nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;
  BY_HANDLE_FILE_INFORMATION information{};
  const bool read = GetFileInformationByHandle(handle, &information) != FALSE &&
      (information.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0 &&
      (information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
  if (!read) {
    CloseHandle(handle);
    return false;
  }
  if (capture) {
    journal->directory_owned = true;
    journal->directory_volume = information.dwVolumeSerialNumber;
    journal->directory_index_low = information.nFileIndexLow;
    journal->directory_index_high = information.nFileIndexHigh;
    CloseHandle(handle);
    return true;
  }
  const bool matches = journal->directory_owned && journal->directory_volume == information.dwVolumeSerialNumber &&
         journal->directory_index_low == information.nFileIndexLow &&
         journal->directory_index_high == information.nFileIndexHigh;
  FILE_DISPOSITION_INFO disposition{};
  disposition.DeleteFile = TRUE;
  const bool removed = matches && SetFileInformationByHandle(handle, FileDispositionInfo,
                                                             &disposition, sizeof(disposition));
  CloseHandle(handle);
  return removed;
}

class Session {
 public:
  Session(HANDLE parent, HANDLE pipe, const std::wstring& directory)
      : parent_(parent), pipe_(pipe), directory_(directory) {}

  ~Session() { Disconnect(); Release(); }

  SafeNativeReply Recover() {
    if (!Acquire()) return Failure("busy", true);
    bool present = false;
    if (!ReadProxyJournal(directory_, &journal_, &present)) return Failure("previousSession", true);
    if (!present) {
      Release();
      return SafeNativeReply{};
    }
    has_journal_ = true;
    if (journal_.core_pid != 0) {
      HANDLE process = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION,
                                    FALSE, journal_.core_pid);
      if (process != nullptr) {
        FILETIME creation{}, exit{}, kernel{}, user{};
        const bool matches = GetProcessTimes(process, &creation, &exit, &kernel, &user) &&
            creation.dwLowDateTime == journal_.core_creation.dwLowDateTime &&
            creation.dwHighDateTime == journal_.core_creation.dwHighDateTime;
        const bool stopped = WaitForSingleObject(process, 5000) == WAIT_OBJECT_0;
        CloseHandle(process);
        if (matches && !stopped) return Failure("previousSession", true);
      } else if (GetLastError() != ERROR_INVALID_PARAMETER) {
        return Failure("previousSession", true);
      }
    }
    return Disconnect();
  }

  SafeNativeReply Connect(const ConnectRequest& request) {
    if (core_ != nullptr || has_journal_) return Failure("busy", has_journal_);
    if (!ValidateConnectRequest(request) || request.mode != "systemProxy") {
      return Failure("configValidation");
    }
    bool previous = false;
    ProxyJournal old;
    if (!Acquire()) return Failure("busy");
    if (!ReadProxyJournal(directory_, &old, &previous) || previous) {
      return Failure("previousSession", true);
    }
    journal_ = {};
    journal_.session_id = request.session_id;
    journal_.phase = "prepared";
    if (QueryWindowsProxy(&journal_.original) != ProxySettingsError::none) {
      Release();
      return Failure("proxySetup");
    }
    journal_.owned = journal_.original;
    if (!WriteProxyJournal(directory_, journal_)) {
      Release();
      return Failure("storage", true);
    }
    has_journal_ = true;
    const auto session_directory = directory_ + L"\\" +
        std::wstring(request.session_id.begin(), request.session_id.end());
    if (GetFileAttributesW(session_directory.c_str()) != INVALID_FILE_ATTRIBUTES) {
      return FailAndCleanup("conflict");
    }
    const DWORD directory_error = GetLastError();
    if (directory_error != ERROR_FILE_NOT_FOUND ||
        !CreateProtectedDirectory(session_directory) ||
        !DirectoryIdentity(session_directory, &journal_, true) ||
        !WritePhase("prepared")) return FailAndCleanup("storage");
    core_ = std::make_unique<OwnedCore>();
    if (!core_->Prepare(request, ExecutableDirectory() + L"\\client_xray", session_directory) ||
        !core_->Validate()) return FailAndCleanup(core_->error());
    if (!WritePhase("configValidated") || !ParentAlive()) return FailAndCleanup("cancelled");
    if (!core_->Start([this](const CoreProcessIdentity& identity) {
          journal_.core_pid = identity.process_id;
          journal_.core_creation = identity.creation_time;
          return ParentAlive() && WritePhase("runtimeStarted");
        })) return FailAndCleanup(core_->error());
    port_ = static_cast<uint16_t>(request.proxy_port);
    bool verified = false;
    const auto deadline = GetTickCount64() + 5000;
    while (ParentAlive() && core_->Alive() && GetTickCount64() < deadline) {
      if (core_->VerifyProxyTraffic(port_)) {
        verified = true;
        break;
      }
      Sleep(100);
    }
    if (!verified || !ParentAlive()) return FailAndCleanup("connectivity");
    WindowsProxySnapshot actual;
    const auto applied = ActivateWindowsProxy(
        journal_.original, port_, [this](const WindowsProxySnapshot& intent) {
          journal_.owned = intent;
          journal_.proxy_write_incomplete = true;
          return ParentAlive() && WritePhase("proxyWriteIntent");
        }, &actual);
    if (applied != ProxySettingsError::none) return FailAndCleanup("proxySetup");
    journal_.owned = std::move(actual);
    journal_.proxy_write_incomplete = false;
    if (!WritePhase("modeApplied") || !ParentAlive() ||
        !core_->VerifyProxyTraffic(port_) || !WritePhase("readinessConfirmed")) {
      return FailAndCleanup("connectivity");
    }
    reply_.state = "connected";
    reply_.session_id = request.session_id;
    reply_.mode = "systemProxy";
    reply_.runtime_alive = true;
    reply_.integration_ready = true;
    reply_.traffic_verified = true;
    reply_.cleanup_verified = false;
    return reply_;
  }

  SafeNativeReply Status() {
    if (core_ == nullptr) return reply_;
    if (!core_->Alive()) return FailAndCleanup("runtimeExited");
    WindowsProxySnapshot current;
    if (QueryWindowsProxy(&current) != ProxySettingsError::none ||
        !(current == journal_.owned)) return FailAndCleanup("proxySetup");
    if (GetTickCount64() >= next_probe_) {
      next_probe_ = GetTickCount64() + 15000;
      if (!core_->VerifyProxyTraffic(port_)) return FailAndCleanup("connectivity");
    }
    return reply_;
  }

  SafeNativeReply Disconnect() {
    if (!has_journal_) {
      core_.reset();
      Release();
      reply_ = {};
      return reply_;
    }
    if (!WritePhase("teardownStarted")) return reply_ = Failure("recoveryFailed", true);
    if (core_ != nullptr && !core_->Stop()) return reply_ = Failure("recoveryFailed", true);
    core_.reset();
    if (RestoreWindowsProxy(journal_.original, journal_.owned,
                            journal_.proxy_write_incomplete, journal_.proxy_restore_incomplete, [this] {
                              journal_.proxy_restore_incomplete = true;
                              return WriteProxyJournal(directory_, journal_);
                            }) != ProxySettingsError::none) {
      return reply_ = Failure("recoveryFailed", true);
    }
    journal_.proxy_write_incomplete = false;
    journal_.proxy_restore_incomplete = false;
    if (!WritePhase("baselineRestored")) return reply_ = Failure("recoveryFailed", true);
    const auto session_directory = directory_ + L"\\" +
        std::wstring(journal_.session_id.begin(), journal_.session_id.end());
    if (GetFileAttributesW(session_directory.c_str()) != INVALID_FILE_ATTRIBUTES) {
      if (!DirectoryIdentity(session_directory, &journal_, false)) {
        return reply_ = Failure("recoveryFailed", true);
      }
    } else if (GetLastError() != ERROR_FILE_NOT_FOUND && GetLastError() != ERROR_PATH_NOT_FOUND) {
      return reply_ = Failure("recoveryFailed", true);
    }
    if (!DeleteProxyJournal(directory_)) return reply_ = Failure("recoveryFailed", true);
    has_journal_ = false;
    Release();
    reply_ = {};
    return reply_;
  }

  bool ParentAlive() const {
    DWORD available = 0;
    return WaitForSingleObject(parent_, 0) == WAIT_TIMEOUT &&
           PeekNamedPipe(pipe_, nullptr, 0, nullptr, &available, nullptr) != FALSE;
  }

 private:
  bool Acquire() {
    if (owns_mutex_) return true;
    std::wstring sid;
    if (!ClientUserSid(&sid)) return false;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    const std::wstring sddl = L"D:P(A;;0x001f0001;;;SY)(A;;0x001f0001;;;BA)(A;;0x00100001;;;AU)";
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) return false;
    SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
    ownership_ = CreateMutexExW(&attributes, kClientOwnershipMutexName, 0,
        SYNCHRONIZE | MUTEX_MODIFY_STATE | READ_CONTROL);
    LocalFree(descriptor);
    if (ownership_ == nullptr) return false;
    PSECURITY_DESCRIPTOR actual = nullptr;
    PSID owner = nullptr;
    PACL acl = nullptr;
    PSID initiating = nullptr;
    bool valid = ConvertStringSidToSidW(sid.c_str(), &initiating) &&
        GetSecurityInfo(ownership_, SE_KERNEL_OBJECT,
            OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
            &owner, nullptr, &acl, nullptr, &actual) == ERROR_SUCCESS &&
        acl != nullptr && acl->AceCount == 3;
    bool owner_valid = valid && EqualSid(owner, initiating);
    for (const auto type : {WinLocalSystemSid, WinBuiltinAdministratorsSid,
                           WinAuthenticatedUserSid}) {
      std::array<BYTE, SECURITY_MAX_SID_SIZE> expected{};
      DWORD size = static_cast<DWORD>(expected.size());
      if (!CreateWellKnownSid(type, nullptr, expected.data(), &size)) {
        valid = false;
        break;
      }
      if (type != WinAuthenticatedUserSid && valid && EqualSid(owner, expected.data())) {
        owner_valid = true;
      }
      size_t matches = 0;
      for (DWORD index = 0; valid && index < acl->AceCount; ++index) {
        void* raw = nullptr;
        if (!GetAce(acl, index, &raw)) { valid = false; break; }
        const auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
        if (ace->Header.AceType != ACCESS_ALLOWED_ACE_TYPE || ace->Header.AceFlags != 0) {
          valid = false;
          break;
        }
        if (EqualSid(const_cast<DWORD*>(&ace->SidStart), expected.data())) {
          const DWORD mask = type == WinAuthenticatedUserSid ? 0x00100001 : MUTEX_ALL_ACCESS;
          if (ace->Mask != mask) valid = false;
          ++matches;
        }
      }
      valid = valid && matches == 1;
    }
    if (initiating != nullptr) LocalFree(initiating);
    if (actual != nullptr) LocalFree(actual);
    if (!valid || !owner_valid) { CloseHandle(ownership_); ownership_ = nullptr; return false; }
    const DWORD acquired = WaitForSingleObject(ownership_, 0);
    owns_mutex_ = acquired == WAIT_OBJECT_0 || acquired == WAIT_ABANDONED;
    if (!owns_mutex_) { CloseHandle(ownership_); ownership_ = nullptr; }
    return owns_mutex_;
  }

  void Release() {
    if (owns_mutex_) ReleaseMutex(ownership_);
    owns_mutex_ = false;
    if (ownership_ != nullptr) { CloseHandle(ownership_); ownership_ = nullptr; }
  }

  bool WritePhase(const std::string& phase) {
    journal_.phase = phase;
    return WriteProxyJournal(directory_, journal_);
  }

  SafeNativeReply FailAndCleanup(std::string error) {
    const auto cleaned = Disconnect();
    reply_ = Failure(error, !cleaned.cleanup_verified);
    return reply_;
  }

  HANDLE parent_;
  HANDLE pipe_;
  HANDLE ownership_ = nullptr;
  bool owns_mutex_ = false;
  std::wstring directory_;
  ProxyJournal journal_;
  bool has_journal_ = false;
  std::unique_ptr<OwnedCore> core_;
  uint16_t port_ = 0;
  ULONGLONG next_probe_ = 0;
  SafeNativeReply reply_;
};

}

ProxyGuardian::ProxyGuardian() = default;

ProxyGuardian::~ProxyGuardian() {
  if (pipe_ != INVALID_HANDLE_VALUE) Disconnect();
  Close();
}

bool ProxyGuardian::EnsureStarted() {
  if (process_ != nullptr && WaitForSingleObject(process_, 0) == WAIT_TIMEOUT &&
      pipe_ != INVALID_HANDLE_VALUE) return true;
  Close();
  cancelled_ = false;
  bundle_ = std::make_unique<ProtectedBundle>();
  if (!bundle_->Open(L"freely.exe")) { Close(); return false; }
  std::wstring sid;
  if (!ClientUserSid(&sid)) return false;
  std::array<uint8_t, 16> random{};
  if (BCryptGenRandom(nullptr, random.data(), static_cast<ULONG>(random.size()),
                      BCRYPT_USE_SYSTEM_PREFERRED_RNG) < 0) return false;
  std::wstring token;
  constexpr wchar_t digits[] = L"0123456789abcdef";
  for (const auto byte : random) {
    token.push_back(digits[byte >> 4]);
    token.push_back(digits[byte & 15]);
  }
  const auto pipe_name = L"\\\\.\\pipe\\freely-proxy-" + token;
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  const auto sddl = L"D:P(A;;GA;;;SY)(A;;GA;;;" + sid + L")";
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1,
                                                            &descriptor, nullptr)) return false;
  SECURITY_ATTRIBUTES attributes{};
  attributes.nLength = sizeof(attributes);
  attributes.lpSecurityDescriptor = descriptor;
  {
    std::lock_guard<std::mutex> lock(cancel_mutex_);
    pipe_ = CreateNamedPipeW(pipe_name.c_str(), PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED |
                              FILE_FLAG_FIRST_PIPE_INSTANCE,
                           PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT |
                              PIPE_REJECT_REMOTE_CLIENTS,
                           1, 65536, 65536, 0, &attributes);
  }
  LocalFree(descriptor);
  if (pipe_ == INVALID_HANDLE_VALUE) return false;
  const auto executable = bundle_->root() + L"\\freely_proxy_guardian.exe";
  FILETIME creation{}, exit{}, kernel{}, user{};
  if (!GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user)) {
    Close();
    return false;
  }
  const uint64_t created = (static_cast<uint64_t>(creation.dwHighDateTime) << 32) |
                           creation.dwLowDateTime;
  std::wstring command = L"\"" + executable + L"\" --pipe " + pipe_name +
                         L" --parent-pid " + std::to_wstring(GetCurrentProcessId()) +
                         L" --parent-created " + std::to_wstring(created);
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION child{};
  std::array<wchar_t, 32768> windows{};
  const UINT windows_length = GetWindowsDirectoryW(windows.data(), static_cast<UINT>(windows.size()));
  if (windows_length == 0 || windows_length >= windows.size()) { Close(); return false; }
  const std::wstring windows_directory(windows.data());
  std::wstring environment;
  for (const auto& entry : {L"PATH=" + windows_directory + L"\\System32",
                            L"SystemRoot=" + windows_directory,
                            L"WINDIR=" + windows_directory}) {
    environment.append(entry);
    environment.push_back(L'\0');
  }
  environment.push_back(L'\0');
  if (!CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr, FALSE,
                       CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT, environment.data(), bundle_->root().c_str(),
                       &startup, &child)) {
    Close();
    return false;
  }
  process_ = child.hProcess;
  CloseHandle(child.hThread);
  OVERLAPPED connection{};
  connection.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  const BOOL connected = ConnectNamedPipe(pipe_, &connection);
  DWORD error = connected ? ERROR_SUCCESS : GetLastError();
  bool ready = error == ERROR_SUCCESS || error == ERROR_PIPE_CONNECTED;
  if (error == ERROR_IO_PENDING) {
    HANDLE waits[]{connection.hEvent, process_};
    ready = WaitForMultipleObjects(2, waits, FALSE, 2000) == WAIT_OBJECT_0;
    DWORD transferred = 0;
    if (ready) ready = GetOverlappedResult(pipe_, &connection, &transferred, FALSE) != FALSE;
    else {
      CancelIoEx(pipe_, &connection);
      GetOverlappedResult(pipe_, &connection, &transferred, TRUE);
    }
  }
  CloseHandle(connection.hEvent);
  ULONG peer = 0;
  ready = ready && GetNamedPipeClientProcessId(pipe_, &peer) && peer == child.dwProcessId &&
          bundle_->MatchesProcess(process_, L"freely_proxy_guardian.exe");
  if (!ready) Close();
  return ready;
}

SafeNativeReply ProxyGuardian::Exchange(uint32_t operation, const ConnectRequest* request) {
  const auto deadline = GetTickCount64() + (operation == kConnect ? 24000 : 2000);
  if (!EnsureStarted()) return Failure("runtimeIntegrity");
  GuardianDeadline(deadline);
  bool sent = GuardianWrite(pipe_, &operation, sizeof(operation));
  if (request != nullptr) {
    sent = sent && GuardianWriteText(pipe_, request->session_id) &&
           GuardianWriteText(pipe_, request->mode) &&
           GuardianWriteText(pipe_, request->configuration) &&
           GuardianWrite(pipe_, &request->proxy_port, sizeof(request->proxy_port));
  }
  SafeNativeReply reply;
  if (!sent || !GuardianReadReply(pipe_, &reply)) {
    Close();
    return Failure("recoveryFailed", true);
  }
  return reply;
}

SafeNativeReply ProxyGuardian::Recover() { return Exchange(kRecover, nullptr); }

SafeNativeReply ProxyGuardian::Connect(const ConnectRequest& request,
                                      const std::atomic_bool& cancelled) {
  if (cancelled) return Failure("cancelled");
  auto reply = Exchange(kConnect, &request);
  if (cancelled || cancelled_) {
    const auto cleaned = Disconnect();
    return Failure("cancelled", !cleaned.cleanup_verified);
  }
  return reply;
}

SafeNativeReply ProxyGuardian::Status() { return Exchange(kStatus, nullptr); }
SafeNativeReply ProxyGuardian::Disconnect() { return Exchange(kDisconnect, nullptr); }

void ProxyGuardian::Cancel() {
  cancelled_ = true;
  std::lock_guard<std::mutex> lock(cancel_mutex_);
  if (pipe_ != INVALID_HANDLE_VALUE) CancelIoEx(pipe_, nullptr);
}

void ProxyGuardian::Close() {
  {
    std::lock_guard<std::mutex> lock(cancel_mutex_);
    if (pipe_ != INVALID_HANDLE_VALUE) {
      CancelIoEx(pipe_, nullptr);
      CloseHandle(pipe_);
      pipe_ = INVALID_HANDLE_VALUE;
    }
  }
  if (process_ != nullptr) {
    WaitForSingleObject(process_, 1000);
    CloseHandle(process_);
    process_ = nullptr;
  }
  bundle_.reset();
}

int RunProxyGuardian(const std::wstring& pipe_name, DWORD parent_pid,
                     uint64_t parent_created) {
  if (pipe_name.size() != 54 || pipe_name.rfind(L"\\\\.\\pipe\\freely-proxy-", 0) != 0 ||
      parent_pid == 0) return 1;
  if (!std::all_of(pipe_name.begin() + 22, pipe_name.end(), [](wchar_t value) {
        return (value >= L'0' && value <= L'9') || (value >= L'a' && value <= L'f');
      })) return 1;
  ProtectedBundle bundle;
  if (!bundle.Open(L"freely_proxy_guardian.exe")) return 1;
  HANDLE parent = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parent_pid);
  if (parent != nullptr && !bundle.MatchesProcess(parent, L"freely.exe")) {
    CloseHandle(parent);
    return 1;
  }
  if (parent == nullptr) return 1;
  HANDLE pipe = CreateFileW(pipe_name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                            OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
  if (pipe == INVALID_HANDLE_VALUE || !ParentPeer(pipe, parent_pid, parent_created)) {
    if (pipe != INVALID_HANDLE_VALUE) CloseHandle(pipe);
    CloseHandle(parent);
    return 1;
  }
  std::wstring directory;
  std::wstring sid;
  if (!ClientRecoveryDirectory(&directory, true) || !ClientUserSid(&sid)) {
    CloseHandle(pipe);
    CloseHandle(parent);
    return 1;
  }
  {
    Session session(parent, pipe, directory);
    while (session.ParentAlive()) {
      DWORD available = 0;
      if (!PeekNamedPipe(pipe, nullptr, 0, nullptr, &available, nullptr)) break;
      if (available == 0) {
        session.Status();
        Sleep(100);
        continue;
      }
      uint32_t operation = 0;
      GuardianDeadline(GetTickCount64() + 2500);
      if (!GuardianRead(pipe, &operation, sizeof(operation))) break;
      GuardianDeadline(GetTickCount64() + (operation == kConnect ? 24000 : 2500));
      SafeNativeReply reply;
      if (operation == kRecover) reply = session.Recover();
      else if (operation == kDisconnect) reply = session.Disconnect();
      else if (operation == kStatus) reply = session.Status();
      else if (operation == kConnect) {
        ConnectRequest request;
        if (!GuardianReadText(pipe, &request.session_id) ||
            !GuardianReadText(pipe, &request.mode) ||
            !GuardianReadText(pipe, &request.configuration) ||
            !GuardianRead(pipe, &request.proxy_port, sizeof(request.proxy_port))) break;
        reply = session.Connect(request);
        SecureZeroMemory(request.configuration.data(), request.configuration.size());
      } else {
        break;
      }
      if (!GuardianWriteReply(pipe, reply)) break;
    }
  }
  CloseHandle(pipe);
  CloseHandle(parent);
  return 0;
}

}
