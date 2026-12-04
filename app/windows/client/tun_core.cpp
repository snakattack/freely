#include "tun_core.h"

#include <bcrypt.h>
#include <iphlpapi.h>
#include <sddl.h>
#include <winhttp.h>
#include <winsock2.h>

#include <array>
#include <atomic>
#include <cstdint>
#include <thread>
#include <vector>
#include "tun_journal.h"

namespace freely::client {
namespace {

constexpr char kCoreSha256[] =
    "15c2d007954ac53ba69b80ec91242786b3c0b71d52649165b4ca1d5cc96ef8f1";
constexpr char kWintunSha256[] =
    "e5da8447dc2c320edc0fc52fa01885c103de8c118481f683643cacc3220dafce";

struct InternetHandle {
  HINTERNET value = nullptr;
  ~InternetHandle() { if (value != nullptr) WinHttpCloseHandle(value); }
};

std::wstring Environment(const std::wstring& session_directory) {
  wchar_t system[MAX_PATH]{};
  const UINT length = GetSystemDirectoryW(system, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return {};
  std::wstring root(system);
  const auto slash = root.find_last_of(L'\\');
  if (slash == std::wstring::npos) return {};
  root.resize(slash);
  std::wstring result;
  for (const auto& item : {L"PATH=" + std::wstring(system),
                           L"SystemRoot=" + root,
                           L"TEMP=" + session_directory,
                           L"TMP=" + session_directory,
                           L"WINDIR=" + root}) {
    result += item;
    result.push_back(L'\0');
  }
  result.push_back(L'\0');
  return result;
}

bool OwnedListener(uint16_t port, DWORD process_id) {
  ULONG size = 0;
  DWORD result = GetExtendedTcpTable(nullptr, &size, FALSE, AF_INET,
                                     TCP_TABLE_OWNER_PID_LISTENER, 0);
  if (result != ERROR_INSUFFICIENT_BUFFER || size > 1024 * 1024) return false;
  std::vector<uint8_t> bytes(size);
  result = GetExtendedTcpTable(bytes.data(), &size, FALSE, AF_INET,
                               TCP_TABLE_OWNER_PID_LISTENER, 0);
  if (result != NO_ERROR) return false;
  const auto* table = reinterpret_cast<const MIB_TCPTABLE_OWNER_PID*>(bytes.data());
  for (DWORD index = 0; index < table->dwNumEntries; ++index) {
    const auto& row = table->table[index];
    if (row.dwOwningPid == process_id && row.dwLocalAddr == htonl(INADDR_LOOPBACK) &&
        ntohs(static_cast<u_short>(row.dwLocalPort)) == port) return true;
  }
  return false;
}

}

TunCore::TunCore() {
  job_ = CreateJobObjectW(nullptr, nullptr);
  if (job_ != nullptr) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE |
                                             JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    if (!SetInformationJobObject(job_, JobObjectExtendedLimitInformation, &limits,
                                  sizeof(limits))) {
      CloseHandle(job_);
      job_ = nullptr;
    }
  }
}

TunCore::~TunCore() {
  Stop();
  if (input_writer_ != nullptr) CloseHandle(input_writer_);
  SecureZeroMemory(configuration_.data(), configuration_.size());
  if (job_ != nullptr) CloseHandle(job_);
  for (HANDLE handle : locked_handles_) CloseHandle(handle);
}

bool TunCore::LockDirectoryTree(const std::wstring& path) {
  if (!IsProtectedTunPath(path, true) || path.size() < 3 || path[1] != L':' || path[2] != L'\\' ||
      path.find(L"..") != std::wstring::npos || path.find(L'/') != std::wstring::npos) {
    return false;
  }
  for (size_t end = path.find(L'\\', 3);; end = path.find(L'\\', end + 1)) {
    const auto part = end == std::wstring::npos ? path : path.substr(0, end);
    HANDLE directory = CreateFileW(part.c_str(), FILE_READ_ATTRIBUTES,
                                   FILE_SHARE_READ, nullptr,
                                   OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
                                       FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (directory == INVALID_HANDLE_VALUE) return false;
    FILE_ATTRIBUTE_TAG_INFO attributes{};
    if (!GetFileInformationByHandleEx(directory, FileAttributeTagInfo, &attributes,
                                      sizeof(attributes)) ||
        (attributes.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
        (attributes.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
      CloseHandle(directory);
      return false;
    }
    locked_handles_.push_back(directory);
    if (end == std::wstring::npos) break;
  }
  return true;
}

bool TunCore::VerifyArtifact(const std::wstring& path,
                               const std::string& expected_hash) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  FILE_ATTRIBUTE_TAG_INFO attributes{};
  LARGE_INTEGER length{};
  if (!GetFileInformationByHandleEx(file, FileAttributeTagInfo, &attributes,
                                    sizeof(attributes)) ||
      (attributes.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT |
                                    FILE_ATTRIBUTE_DIRECTORY)) != 0 ||
      !GetFileSizeEx(file, &length) || length.QuadPart < 1 ||
      length.QuadPart > 128 * 1024 * 1024) {
    CloseHandle(file);
    return false;
  }
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  bool verified = false;
  if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) >= 0 &&
      BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) >= 0) {
    std::array<uint8_t, 65536> bytes{};
    DWORD count = 0;
    bool success = true;
    for (;;) {
      if (!ReadFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &count, nullptr)) {
        success = false;
        break;
      }
      if (count == 0) break;
      if (BCryptHashData(hash, bytes.data(), count, 0) < 0) {
        success = false;
        break;
      }
    }
    std::array<uint8_t, 32> digest{};
    if (success && BCryptFinishHash(hash, digest.data(),
                                    static_cast<ULONG>(digest.size()), 0) >= 0) {
      constexpr char alphabet[] = "0123456789abcdef";
      std::string encoded;
      for (const auto byte : digest) {
        encoded.push_back(alphabet[byte >> 4]);
        encoded.push_back(alphabet[byte & 15]);
      }
      verified = encoded == expected_hash;
    }
  }
  if (hash != nullptr) BCryptDestroyHash(hash);
  if (algorithm != nullptr) BCryptCloseAlgorithmProvider(algorithm, 0);
  if (verified) locked_handles_.push_back(file);
  else CloseHandle(file);
  return verified;
}

bool TunCore::Prepare(const ConnectRequest& request,
                         const std::wstring& artifact_directory,
                         const std::wstring& session_directory) {
  if (job_ == nullptr || process_ != nullptr || request.configuration.empty() || request.configuration.size() > 16384 ||
      request.mode != "tun") {
    error_ = "configValidation";
    return false;
  }
  artifact_directory_ = artifact_directory;
  session_directory_ = session_directory;
  executable_ = artifact_directory + L"\\xray.exe";
  configuration_ = request.configuration;
  if (!LockDirectoryTree(artifact_directory) || !LockDirectoryTree(session_directory) ||
      !VerifyArtifact(executable_, kCoreSha256) ||
      !VerifyArtifact(artifact_directory + L"\\wintun.dll", kWintunSha256)) {
    error_ = "runtimeIntegrity";
    return false;
  }
  return true;
}

bool TunCore::Launch(bool test, PROCESS_INFORMATION* process) {
  SECURITY_ATTRIBUTES attributes{};
  attributes.nLength = sizeof(attributes);
  attributes.bInheritHandle = TRUE;
  HANDLE input_reader = nullptr;
  HANDLE input_writer = nullptr;
  if (!CreatePipe(&input_reader, &input_writer, &attributes, 65536) ||
      !SetHandleInformation(input_writer, HANDLE_FLAG_INHERIT, 0)) {
    if (input_reader != nullptr) CloseHandle(input_reader);
    if (input_writer != nullptr) CloseHandle(input_writer);
    return false;
  }
  HANDLE null_output = CreateFileW(L"NUL", GENERIC_WRITE | GENERIC_READ,
                                   FILE_SHARE_READ | FILE_SHARE_WRITE, &attributes,
                                   OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (null_output == INVALID_HANDLE_VALUE) {
    CloseHandle(input_reader);
    CloseHandle(input_writer);
    return false;
  }
  STARTUPINFOEXW startup{};
  startup.StartupInfo.cb = sizeof(startup);
  startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
  startup.StartupInfo.hStdInput = input_reader;
  startup.StartupInfo.hStdOutput = null_output;
  startup.StartupInfo.hStdError = null_output;
  SIZE_T attribute_size = 0;
  InitializeProcThreadAttributeList(nullptr, 1, 0, &attribute_size);
  std::vector<uint8_t> attribute_bytes(attribute_size);
  startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(
      attribute_bytes.data());
  HANDLE inherited_handles[]{null_output, input_reader};
  if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0,
                                         &attribute_size) ||
      !UpdateProcThreadAttribute(startup.lpAttributeList, 0,
                                 PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited_handles,
                                 sizeof(inherited_handles), nullptr, nullptr)) {
    CloseHandle(null_output);
    CloseHandle(input_reader);
    CloseHandle(input_writer);
    return false;
  }
  std::wstring command = L"\"" + executable_ + L"\" run " +
                         (test ? L"-test " : L"") +
                         L"-format json -c stdin:";
  auto environment = Environment(session_directory_);
  const bool launched = !environment.empty() &&
      CreateProcessW(executable_.c_str(), command.data(), nullptr, nullptr, TRUE,
                      CREATE_SUSPENDED | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT |
                          EXTENDED_STARTUPINFO_PRESENT,
                      environment.data(), artifact_directory_.c_str(), &startup.StartupInfo,
                      process) != FALSE;
  DeleteProcThreadAttributeList(startup.lpAttributeList);
  CloseHandle(null_output);
  CloseHandle(input_reader);
  if (!launched) {
    CloseHandle(input_writer);
    return false;
  }
  if (!AssignProcessToJobObject(job_, process->hProcess)) {
    TerminateProcess(process->hProcess, 1);
    WaitForSingleObject(process->hProcess, 5000);
    CloseHandle(process->hThread);
    CloseHandle(process->hProcess);
    *process = {};
    CloseHandle(input_writer);
    return false;
  }
  input_writer_ = input_writer;
  return true;
}

bool TunCore::FeedConfiguration() {
  if (input_writer_ == nullptr) return false;
  HANDLE input = input_writer_;
  input_writer_ = nullptr;
  HANDLE completed = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (completed == nullptr) {
    CloseHandle(input);
    return false;
  }
  std::atomic_bool success{false};
  std::thread writer([this, input, completed, &success]() {
    DWORD count = 0;
    success = WriteFile(input, configuration_.data(),
                        static_cast<DWORD>(configuration_.size()), &count, nullptr) &&
              count == configuration_.size();
    CloseHandle(input);
    SetEvent(completed);
  });
  if (WaitForSingleObject(completed, 3000) != WAIT_OBJECT_0) {
    Stop();
    CancelSynchronousIo(writer.native_handle());
  }
  writer.join();
  CloseHandle(completed);
  return success;
}

bool TunCore::Validate(const std::function<bool()>& cancelled, uint64_t deadline,
                       const std::function<bool(const TunProcessIdentity&)>& before_resume) {
  PROCESS_INFORMATION validator{};
  if (!Launch(true, &validator)) {
    error_ = "configValidation";
    return false;
  }
  TunProcessIdentity identity;
  identity.process_id = validator.dwProcessId;
  FILETIME exit{}, kernel{}, user{};
  const bool started = !cancelled() &&
      GetProcessTimes(validator.hProcess, &identity.creation_time, &exit, &kernel, &user) &&
      before_resume(identity) && ResumeThread(validator.hThread) != MAXDWORD && FeedConfiguration();
  DWORD wait = WAIT_TIMEOUT;
  while (started && !cancelled() && GetTickCount64() < deadline &&
         (wait = WaitForSingleObject(validator.hProcess, 50)) == WAIT_TIMEOUT) {}
  DWORD exit_code = 1;
  const bool passed = !cancelled() && started && wait == WAIT_OBJECT_0 &&
      GetExitCodeProcess(validator.hProcess, &exit_code) && exit_code == 0;
  if (wait != WAIT_OBJECT_0) {
    TerminateProcess(validator.hProcess, 1);
    WaitForSingleObject(validator.hProcess, 1000);
  }
  CloseHandle(validator.hThread);
  CloseHandle(validator.hProcess);
  if (!passed) error_ = "configValidation";
  return passed;
}

bool TunCore::Start(
    const std::function<bool(const TunProcessIdentity&)>& before_resume) {
  PROCESS_INFORMATION process{};
  if (!Launch(false, &process)) return false;
  TunProcessIdentity identity;
  identity.process_id = process.dwProcessId;
  FILETIME exit{}, kernel{}, user{};
  if (!GetProcessTimes(process.hProcess, &identity.creation_time, &exit, &kernel, &user) ||
      !before_resume(identity) || ResumeThread(process.hThread) == MAXDWORD ||
      !FeedConfiguration()) {
    TerminateProcess(process.hProcess, 1);
    WaitForSingleObject(process.hProcess, 5000);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return false;
  }
  CloseHandle(process.hThread);
  process_ = process.hProcess;
  return true;
}

bool TunCore::Alive() const {
  return process_ != nullptr && WaitForSingleObject(process_, 0) == WAIT_TIMEOUT;
}

bool TunCore::VerifyProxyTraffic(uint16_t port) const {
  if (!Alive() || !OwnedListener(port, GetProcessId(process_))) return false;
  const auto proxy = L"127.0.0.1:" + std::to_wstring(port);
  InternetHandle session{WinHttpOpen(L"Freely/1", WINHTTP_ACCESS_TYPE_NAMED_PROXY,
                                     proxy.c_str(), WINHTTP_NO_PROXY_BYPASS, 0)};
  if (session.value == nullptr ||
      !WinHttpSetTimeouts(session.value, 500, 500, 500, 500)) return false;
  DWORD retries = 0;
  if (!WinHttpSetOption(session.value, WINHTTP_OPTION_CONNECT_RETRIES, &retries,
                        sizeof(retries))) return false;
  InternetHandle connection{WinHttpConnect(session.value, L"www.gstatic.com", 443, 0)};
  if (connection.value == nullptr) return false;
  InternetHandle request{WinHttpOpenRequest(connection.value, L"GET", L"/generate_204",
                                           nullptr, WINHTTP_NO_REFERER,
                                           WINHTTP_DEFAULT_ACCEPT_TYPES,
                                           WINHTTP_FLAG_SECURE)};
  if (request.value == nullptr) return false;
  DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES |
                   WINHTTP_DISABLE_AUTHENTICATION;
  if (!WinHttpSetOption(request.value, WINHTTP_OPTION_DISABLE_FEATURE, &disabled,
                        sizeof(disabled)) ||
      !WinHttpSendRequest(request.value, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                          WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
      !WinHttpReceiveResponse(request.value, nullptr)) return false;
  DWORD status = 0;
  DWORD length = sizeof(status);
  if (!WinHttpQueryHeaders(request.value,
                           WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                           WINHTTP_HEADER_NAME_BY_INDEX, &status, &length,
                           WINHTTP_NO_HEADER_INDEX) || status != 204) return false;
  DWORD available = 0;
  return WinHttpQueryDataAvailable(request.value, &available) && available == 0 && Alive();
}

bool TunCore::Stop() {
  if (job_ == nullptr) return process_ == nullptr;
  JOBOBJECT_BASIC_ACCOUNTING_INFORMATION accounting{};
  if (!QueryInformationJobObject(job_, JobObjectBasicAccountingInformation, &accounting,
                                 sizeof(accounting), nullptr)) {
    error_ = "recoveryFailed";
    return false;
  }
  if (accounting.ActiveProcesses != 0 && !TerminateJobObject(job_, 0)) {
    error_ = "recoveryFailed";
    return false;
  }
  const auto deadline = GetTickCount64() + 5000;
  while (accounting.ActiveProcesses != 0 && GetTickCount64() < deadline) {
    Sleep(10);
    if (!QueryInformationJobObject(job_, JobObjectBasicAccountingInformation, &accounting,
                                   sizeof(accounting), nullptr)) break;
  }
  if (accounting.ActiveProcesses != 0 ||
      (process_ != nullptr && WaitForSingleObject(process_, 0) != WAIT_OBJECT_0)) {
    error_ = "recoveryFailed";
    return false;
  }
  if (process_ != nullptr) CloseHandle(process_);
  process_ = nullptr;
  return true;
}

const std::string& TunCore::error() const {
  return error_;
}

}
