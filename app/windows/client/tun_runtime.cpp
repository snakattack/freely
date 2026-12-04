#include "tun_runtime.h"

#include <objbase.h>
#include <sddl.h>
#include <windns.h>
#include <winhttp.h>
#include <ws2tcpip.h>

#include <array>
#include <algorithm>
#include <utility>
#include <cstring>

#include "tun_adapter.h"
#include "tun_contract.h"
#include "tun_core.h"

namespace freely::client {
namespace {

std::wstring Wide(const std::string& input) {
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.data(), static_cast<int>(input.size()), nullptr, 0);
  if (count <= 0) return {};
  std::wstring output(static_cast<size_t>(count), 0);
  return MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.data(), static_cast<int>(input.size()), output.data(), count) == count ? output : L"";
}

std::string Utf8(const std::wstring& input) {
  const int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, input.data(), static_cast<int>(input.size()), nullptr, 0, nullptr, nullptr);
  if (count <= 0) return {};
  std::string output(static_cast<size_t>(count), 0);
  return WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, input.data(), static_cast<int>(input.size()), output.data(), count, nullptr, nullptr) == count ? output : "";
}

bool Directory(const std::wstring& path, const std::wstring& sid, bool private_access) {
  const DWORD existing = GetFileAttributesW(path.c_str());
  if (existing != INVALID_FILE_ATTRIBUTES) return (existing & FILE_ATTRIBUTE_DIRECTORY) != 0 && IsProtectedTunPath(path, private_access);
  if (GetLastError() != ERROR_FILE_NOT_FOUND && GetLastError() != ERROR_PATH_NOT_FOUND) return false;
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  const std::wstring sddl = L"O:BAG:BAD:P(A;OICI;GA;;;SY)(A;OICI;GA;;;BA)" +
      (private_access ? L"" : L"(A;;0x80;;;" + sid + L")");
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) return false;
  SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
  const bool created = CreateDirectoryW(path.c_str(), &attributes) != FALSE;
  LocalFree(descriptor);
  return created && IsProtectedTunPath(path, private_access);
}

bool Endpoint(ConnectRequest* request, std::string* endpoint, uint16_t* port, uint64_t* physical_luid) {
  JsonValue configuration;
  if (!ParseJson(request->configuration, &configuration)) return false;
  auto& outbound = configuration.object.at("outbounds").array.at(0);
  auto& next = outbound.object.at("settings").object.at("vnext").array.at(0);
  const std::wstring hostname = Wide(next.object.at("address").string);
  if (hostname.empty()) return false;
  ADDRINFOEXW hints{};
  hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM; hints.ai_protocol = IPPROTO_TCP;
  ADDRINFOEXW* addresses = nullptr;
  timeval timeout{2, 0};
  if (GetAddrInfoExW(hostname.c_str(), nullptr, NS_DNS, nullptr, &hints, &addresses, &timeout,
      nullptr, nullptr, nullptr) != 0) return false;
  MIB_IF_ROW2 physical{};
  bool found = false;
  for (auto* current = addresses; current != nullptr; current = current->ai_next) {
    if (current->ai_family != AF_INET && current->ai_family != AF_INET6) continue;
    SOCKADDR_INET address{};
    if (current->ai_addrlen > sizeof(address)) continue;
    std::memcpy(&address, current->ai_addr, current->ai_addrlen);
    MIB_IPFORWARD_ROW2 route{}; SOCKADDR_INET source{};
    if (GetBestRoute2(nullptr, 0, nullptr, &address, 0, &route, &source) != NO_ERROR) continue;
    physical.InterfaceLuid = route.InterfaceLuid;
    if (GetIfEntry2(&physical) != NO_ERROR || physical.Type == IF_TYPE_SOFTWARE_LOOPBACK ||
        physical.OperStatus != IfOperStatusUp || physical.InterfaceLuid.Value == 0) continue;
    char literal[INET6_ADDRSTRLEN]{};
    const void* raw = address.si_family == AF_INET ? static_cast<const void*>(&address.Ipv4.sin_addr) : static_cast<const void*>(&address.Ipv6.sin6_addr);
    if (InetNtopA(address.si_family, raw, literal, INET6_ADDRSTRLEN) == nullptr) continue;
    *endpoint = literal;
    *physical_luid = physical.InterfaceLuid.Value;
    found = true; break;
  }
  FreeAddrInfoExW(addresses);
  if (!found) return false;
  *port = static_cast<uint16_t>(next.object.at("port").integer);
  next.object.at("address").string = *endpoint;
  JsonValue interface_value;
  interface_value.kind = JsonKind::string;
  interface_value.string = Utf8(physical.Alias);
  if (interface_value.string.empty()) return false;
  JsonValue sockopt;
  sockopt.kind = JsonKind::object;
  sockopt.object.emplace("interface", std::move(interface_value));
  outbound.object.at("streamSettings").object.emplace("sockopt", std::move(sockopt));
  std::string normalized = EncodeTunJson(configuration);
  SecureZeroMemory(request->configuration.data(), request->configuration.size());
  request->configuration = std::move(normalized);
  return true;
}

struct DnsProbe {
  volatile LONG references = 2;
  HANDLE completed = nullptr;
  DNS_QUERY_RESULT result{};
  DNS_QUERY_CANCEL cancellation{};
  DNS_QUERY_REQUEST query{};
};

void ReleaseDns(DnsProbe* probe) {
  if (InterlockedDecrement(&probe->references) != 0) return;
  if (probe->result.pQueryRecords != nullptr) DnsRecordListFree(probe->result.pQueryRecords, DnsFreeRecordList);
  if (probe->completed != nullptr) CloseHandle(probe->completed);
  delete probe;
}

void WINAPI DnsComplete(void* context, DNS_QUERY_RESULT*) {
  auto* probe = static_cast<DnsProbe*>(context);
  SetEvent(probe->completed);
  ReleaseDns(probe);
}

bool BoundedDns(WORD type) {
  auto* probe = new DnsProbe;
  probe->completed = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (probe->completed == nullptr) { delete probe; return false; }
  probe->result.Version = DNS_QUERY_RESULTS_VERSION1;
  auto& query = probe->query;
  query.Version = DNS_QUERY_REQUEST_VERSION1;
  query.QueryName = L"www.gstatic.com";
  query.QueryType = type;
  query.QueryOptions = DNS_QUERY_BYPASS_CACHE;
  query.pQueryContext = probe;
  query.pQueryCompletionCallback = DnsComplete;
  const DNS_STATUS status = DnsQueryEx(&query, &probe->result, &probe->cancellation);
  bool passed = false;
  if (status == DNS_REQUEST_PENDING) {
    if (WaitForSingleObject(probe->completed, 500) == WAIT_OBJECT_0)
      passed = probe->result.QueryStatus == ERROR_SUCCESS && probe->result.pQueryRecords != nullptr;
    else DnsCancelQuery(&probe->cancellation);
  } else {
    passed = status == ERROR_SUCCESS && probe->result.pQueryRecords != nullptr;
    ReleaseDns(probe);
  }
  ReleaseDns(probe);
  return passed;
}

bool SystemProbe(const TunNetworkPlan& plan) {
  for (const char* literal : {"1.1.1.1", "2606:4700:4700::1111"}) {
    SOCKADDR_INET address{};
    if (InetPtonA(AF_INET, literal, &address.Ipv4.sin_addr) == 1) address.si_family = AF_INET;
    else if (InetPtonA(AF_INET6, literal, &address.Ipv6.sin6_addr) == 1) address.si_family = AF_INET6;
    else return false;
    MIB_IPFORWARD_ROW2 route{}; SOCKADDR_INET source{};
    if (GetBestRoute2(nullptr, 0, nullptr, &address, 0, &route, &source) != NO_ERROR ||
        route.InterfaceLuid.Value != plan.adapter_luid.Value) return false;
  }
  if (!BoundedDns(DNS_TYPE_A) || !BoundedDns(DNS_TYPE_AAAA)) return false;
  HINTERNET session = WinHttpOpen(L"Freely/1", WINHTTP_ACCESS_TYPE_NO_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if (session == nullptr) return false;
  bool passed = WinHttpSetTimeouts(session, 500, 500, 500, 500) != FALSE;
  HINTERNET connection = passed ? WinHttpConnect(session, L"www.gstatic.com", 443, 0) : nullptr;
  HINTERNET request = connection != nullptr ? WinHttpOpenRequest(connection, L"GET", L"/generate_204", nullptr,
      WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE) : nullptr;
  DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
  DWORD status = 0; DWORD size = sizeof(status); DWORD available = 1;
  passed = request != nullptr && WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, sizeof(disabled)) &&
      WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
      WinHttpReceiveResponse(request, nullptr) && WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
      WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX) && status == 204 &&
      WinHttpQueryDataAvailable(request, &available) && available == 0;
  if (request != nullptr) WinHttpCloseHandle(request);
  if (connection != nullptr) WinHttpCloseHandle(connection);
  WinHttpCloseHandle(session);
  return passed;
}

}

TunRuntime::TunRuntime(std::wstring initiating_sid, std::wstring package_directory,
                       std::wstring recovery_directory, std::function<HANDLE()> ownership_factory)
    : initiating_sid_(std::move(initiating_sid)), package_directory_(std::move(package_directory)),
      recovery_directory_(std::move(recovery_directory)), journal_path_(recovery_directory_ + L"\\tun.session"), ownership_factory_(std::move(ownership_factory)) {
  state_.mode = "tun";
}

TunRuntime::~TunRuntime() {
  Disconnect();
  for (HANDLE handle : staging_locks_) CloseHandle(handle);
  ReleaseOwnership();
}

bool TunRuntime::AcquireOwnership() {
  if (ownership_thread_.joinable()) return false;
  ownership_ = ownership_factory_();
  if (ownership_ == nullptr) return false;
  HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  ownership_release_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (ready == nullptr || ownership_release_ == nullptr) {
    if (ready != nullptr) CloseHandle(ready);
    if (ownership_release_ != nullptr) CloseHandle(ownership_release_);
    ownership_release_ = nullptr; CloseHandle(ownership_); ownership_ = nullptr; return false;
  }
  auto acquired = std::make_shared<std::atomic_bool>(false);
  ownership_thread_ = std::thread([this, ready, acquired] {
    const DWORD wait = WaitForSingleObject(ownership_, 0);
    const bool owned = wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED;
    acquired->store(owned);
    SetEvent(ready);
    if (owned) { WaitForSingleObject(ownership_release_, INFINITE); ReleaseMutex(ownership_); }
  });
  const bool success = WaitForSingleObject(ready, 1000) == WAIT_OBJECT_0 && acquired->load();
  if (!success) ReleaseOwnership();
  CloseHandle(ready);
  return success;
}

void TunRuntime::ReleaseOwnership() {
  if (ownership_release_ != nullptr) SetEvent(ownership_release_);
  if (ownership_thread_.joinable()) ownership_thread_.join();
  if (ownership_release_ != nullptr) CloseHandle(ownership_release_);
  ownership_release_ = nullptr;
  if (ownership_ != nullptr) CloseHandle(ownership_);
  ownership_ = nullptr;
}

SafeNativeReply TunRuntime::Status() {
  std::lock_guard<std::mutex> state(state_mutex_);
  return state_;
}

SafeNativeReply TunRuntime::Reject(const std::string& error) {
  SafeNativeReply reply = Status();
  reply.state = "failed";
  reply.error = error;
  return reply;
}

SafeNativeReply TunRuntime::Fail(const std::string& error) {
  const bool clean = Teardown();
  std::lock_guard<std::mutex> state(state_mutex_);
  state_.state = "failed"; state_.error = error; state_.runtime_alive = core_ != nullptr && core_->Alive();
  state_.integration_ready = false; state_.traffic_verified = false;
  state_.cleanup_verified = clean; state_.recovery_required = !clean;
  return state_;
}

SafeNativeReply TunRuntime::Connect(const ConnectRequest& source, uint64_t generation, uint64_t deadline_tick_ms,
                                    const std::function<bool()>& cancelled) {
  std::lock_guard<std::mutex> operation(operation_mutex_);
  const uint64_t started = GetTickCount64();
  if (!TunDeadlineValid(deadline_tick_ms, started)) return Reject("cancelled");
  const uint64_t deadline = std::min(deadline_tick_ms, started + 18000);
  if (!ValidateConnectRequest(source) || source.mode != "tun" || generation <= generation_ || cancelled()) return Reject("configValidation");
  if (lock_owned_) return Reject("clientSessionActive");
  if (GetFileAttributesW(journal_path_.c_str()) != INVALID_FILE_ATTRIBUTES ||
      GetFileAttributesW((journal_path_ + L".new").c_str()) != INVALID_FILE_ATTRIBUTES) {
    std::lock_guard<std::mutex> state(state_mutex_);
    state_.state = "failed"; state_.error = "recoveryFailed"; state_.cleanup_verified = false; state_.recovery_required = true;
    return state_;
  }
  if (!AcquireOwnership()) return Reject("clientSessionActive");
  lock_owned_ = true; generation_ = generation; proxy_port_ = static_cast<uint16_t>(source.proxy_port);
  {
    std::lock_guard<std::mutex> state(state_mutex_);
    state_ = {}; state_.mode = "tun"; state_.session_id = source.session_id; state_.state = "connecting";
    state_.cleanup_verified = false;
  }
  const auto gate = [&] { return !cancelled() && GetTickCount64() < deadline; };
  const auto separator = recovery_directory_.find_last_of(L'\\');
  if (separator == std::wstring::npos || !IsProtectedTunPath(package_directory_ + L"\\freely_tun_helper.exe", false) ||
      !Directory(recovery_directory_.substr(0, separator), initiating_sid_, false) ||
      !Directory(recovery_directory_, initiating_sid_, false)) return Fail("permissionDenied");
  journal_ = {}; journal_.generation = generation; journal_.initiating_sid = initiating_sid_;
  journal_.stage_directory = recovery_directory_ + L"\\" + Wide(source.session_id);
  journal_.guard.policy.session_id = source.session_id;
  journal_.guard.policy.protected_image = journal_.stage_directory + L"\\xray.exe";
  journal_.network.adapter_name = L"freely-" + Wide(source.session_id);
  if (GetFileAttributesW(journal_.stage_directory.c_str()) != INVALID_FILE_ATTRIBUTES ||
      CoCreateGuid(&journal_.network.adapter_guid) != S_OK ||
      !TunAdapterAbsent(journal_.network.adapter_guid, journal_.network.adapter_name)) {
    journal_ = {}; return Fail("ownershipConflict");
  }
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return Fail("storage");
  if (!Directory(journal_.stage_directory, initiating_sid_, true)) return Fail("permissionDenied");
  const std::wstring packaged = package_directory_ + L"\\client_xray";
  if (!IsProtectedTunPath(packaged + L"\\xray.exe", false) || !IsProtectedTunPath(packaged + L"\\wintun.dll", false) ||
      !CopyFileW((packaged + L"\\xray.exe").c_str(), (journal_.stage_directory + L"\\xray.exe").c_str(), TRUE) ||
      !CopyFileW((packaged + L"\\wintun.dll").c_str(), (journal_.stage_directory + L"\\wintun.dll").c_str(), TRUE)) return Fail("runtimeIntegrity");
  ConnectRequest request = source;
  std::string endpoint; uint16_t port = 0; uint64_t physical = 0;
  if (!gate() || !Endpoint(&request, &endpoint, &port, &physical)) return Fail("outboundBuild");
  core_ = std::make_unique<TunCore>();
  if (!core_->Prepare(request, journal_.stage_directory, journal_.stage_directory)) {
    SecureZeroMemory(request.configuration.data(), request.configuration.size());
    return Fail("runtimeIntegrity");
  }
  SecureZeroMemory(request.configuration.data(), request.configuration.size());
  TunGuardPolicy policy{source.session_id, journal_.stage_directory + L"\\xray.exe", endpoint, port, physical, 0};
  if (PrepareTunGuard(policy, &journal_.guard) != TunGuardError::none) return Fail("protectionFailure");
  journal_.network.adapter_name = L"freely-" + Wide(source.session_id);
  if (!TunAdapterAbsent(journal_.network.adapter_guid, journal_.network.adapter_name) ||
      WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return Fail("storage");
  if (!gate() || InstallTunGuard(journal_.guard) != TunGuardError::none) return Fail("protectionFailure");
  journal_.phase = TunPhase::guard_applied;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return Fail("storage");
  wintun_ = LoadLibraryExW((journal_.stage_directory + L"\\wintun.dll").c_str(), nullptr,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!gate() || !CreateOwnedTunAdapter(wintun_, journal_.network.adapter_guid, journal_.network.adapter_name,
      &adapter_, &journal_.network.adapter_luid)) return Fail("tunSetup");
  const TunGuardPlan original = journal_.guard;
  journal_.guard.policy.tun_luid = journal_.network.adapter_luid.Value;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none ||
      ReplaceTunGuardInterface(original, journal_.guard) != TunGuardError::none) return Fail("protectionFailure");
  TunNetworkPlan network;
  if (PrepareTunNetwork(journal_.network.adapter_guid, journal_.network.adapter_luid, journal_.network.adapter_name,
      endpoint, physical, &network) != TunNetworkError::none) return Fail("tunSetup");
  journal_.network = std::move(network);
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none || !gate() ||
      !core_->Validate([&] { return !gate(); }, deadline, [&](const TunProcessIdentity& identity) {
        journal_.process_id = identity.process_id; journal_.process_created = identity.creation_time;
        return gate() && WriteTunJournal(journal_path_, journal_) == TunJournalError::none;
      }) || VerifyTunGuard(journal_.guard) != TunGuardError::none) return Fail("configValidation");
  journal_.phase = TunPhase::config_validated;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none || !gate() ||
      !core_->Start([&](const TunProcessIdentity& identity) {
        journal_.process_id = identity.process_id; journal_.process_created = identity.creation_time;
        return gate() && WriteTunJournal(journal_path_, journal_) == TunJournalError::none;
      })) return Fail("runtimeStartup");
  journal_.phase = TunPhase::runtime_started;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none || !gate() ||
      VerifyTunGuard(journal_.guard) != TunGuardError::none) return Fail("tunSetup");
  const auto applied = ApplyTunNetwork(journal_.network, [&] { return gate() && WriteTunJournal(journal_path_, journal_) == TunJournalError::none; });
  if (applied != TunNetworkError::none) {
    if (applied == TunNetworkError::conflict) {
      journal_.ownership_conflict = true;
      WriteTunJournal(journal_path_, journal_);
      recovery_unknown_ = true;
    }
    return Fail(applied == TunNetworkError::aborted ? "cancelled" : "tunSetup");
  }
  journal_.phase = TunPhase::mode_applied;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return Fail("storage");
  bool ready = false;
  while (gate() && core_->Alive()) {
    if (core_->VerifyProxyTraffic(static_cast<uint16_t>(source.proxy_port)) && SystemProbe(journal_.network)) { ready = true; break; }
    Sleep(100);
  }
  if (!ready || !gate() || VerifyTunGuard(journal_.guard) != TunGuardError::none ||
      VerifyTunNetwork(journal_.network) != TunNetworkError::none) return Fail("connectivityUnverified");
  journal_.phase = TunPhase::readiness_confirmed;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none || !gate()) return Fail("cancelled");
  std::lock_guard<std::mutex> state(state_mutex_);
  state_.state = "connected"; state_.runtime_alive = true; state_.integration_ready = true;
  state_.traffic_verified = true;
  last_probe_ = GetTickCount64();
  return state_;
}

bool TunRuntime::Teardown() {
  if (recovery_unknown_) { if (core_ != nullptr) core_->Stop(); return false; }
  if (!lock_owned_) return journal_.guard.filters.empty();
  if (journal_.stage_directory.empty()) {
    core_.reset(); lock_owned_ = false; ReleaseOwnership(); return true;
  }
  if (journal_.phase < TunPhase::teardown_started) journal_.phase = TunPhase::teardown_started;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return false;
  if (core_ != nullptr && !core_->Stop()) return false;
  if (!journal_.network.routes.empty() && RestoreTunNetwork(journal_.network) != TunNetworkError::none) return false;
  if (adapter_ != nullptr) {
    if (!CloseOwnedTunAdapter(wintun_, &adapter_, journal_.network.adapter_guid)) return false;
  } else if (!RecoverOwnedTunAdapter(journal_.network.adapter_guid, journal_.network.adapter_luid, journal_.network.adapter_name)) return false;
  if (!TunAdapterAbsent(journal_.network.adapter_guid, journal_.network.adapter_name)) return false;
  if (journal_.phase < TunPhase::baseline_restored) journal_.phase = TunPhase::baseline_restored;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return false;
  if (!journal_.guard.filters.empty()) {
    TunGuardPlan actual = journal_.guard;
    if (!TunGuardAbsent(actual) && VerifyTunGuard(actual) != TunGuardError::none) actual.policy.tun_luid = 0;
    if (RemoveTunGuard(actual) != TunGuardError::none || !TunGuardAbsent(actual)) return false;
  }
  if (journal_.phase < TunPhase::guard_removed) journal_.phase = TunPhase::guard_removed;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none) return false;
  core_.reset();
  if (wintun_ != nullptr) { FreeLibrary(wintun_); wintun_ = nullptr; }
  for (HANDLE handle : staging_locks_) CloseHandle(handle);
  staging_locks_.clear();
  for (const wchar_t* file : {L"xray.exe", L"wintun.dll"}) {
    const std::wstring path = journal_.stage_directory + L"\\" + file;
    if (GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES && GetLastError() == ERROR_FILE_NOT_FOUND) continue;
    if (!IsProtectedTunPath(path, true) || !DeleteFileW(path.c_str())) return false;
  }
  if (GetFileAttributesW(journal_.stage_directory.c_str()) != INVALID_FILE_ATTRIBUTES &&
      (!IsProtectedTunPath(journal_.stage_directory, true) || !RemoveDirectoryW(journal_.stage_directory.c_str()))) return false;
  journal_.phase = TunPhase::complete;
  if (WriteTunJournal(journal_path_, journal_) != TunJournalError::none ||
      DeleteTunJournal(journal_path_, journal_) != TunJournalError::none) return false;
  journal_ = {}; lock_owned_ = false;
  ReleaseOwnership();
  return true;
}

SafeNativeReply TunRuntime::Disconnect(uint64_t generation) {
  std::lock_guard<std::mutex> operation(operation_mutex_);
  if (generation != 0 && generation < generation_) return Status();
  const bool clean = Teardown();
  std::lock_guard<std::mutex> state(state_mutex_);
  state_.state = clean ? "disconnected" : "failed";
  state_.error = clean ? "" : "recoveryFailed";
  state_.runtime_alive = core_ != nullptr && core_->Alive(); state_.integration_ready = false; state_.traffic_verified = false;
  state_.cleanup_verified = clean; state_.recovery_required = !clean;
  return state_;
}

SafeNativeReply TunRuntime::Recover() {
  std::lock_guard<std::mutex> operation(operation_mutex_);
  if (lock_owned_) return Status();
  const DWORD marker = GetFileAttributesW(journal_path_.c_str());
  const DWORD marker_error = marker == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_SUCCESS;
  const DWORD pending = GetFileAttributesW((journal_path_ + L".new").c_str());
  const DWORD pending_error = pending == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_SUCCESS;
  if (marker == INVALID_FILE_ATTRIBUTES && pending == INVALID_FILE_ATTRIBUTES &&
      marker_error == ERROR_FILE_NOT_FOUND && pending_error == ERROR_FILE_NOT_FOUND &&
      IsProtectedTunPath(recovery_directory_, false)) return Status();
  if (!AcquireOwnership()) return Reject("clientSessionActive");
  lock_owned_ = true;
  if (RecoverTunJournal(journal_path_, initiating_sid_, &journal_) != TunJournalError::none || journal_.initiating_sid != initiating_sid_ ||
      journal_.stage_directory != recovery_directory_ + L"\\" + Wide(journal_.guard.policy.session_id) ||
      journal_.guard.policy.protected_image != journal_.stage_directory + L"\\xray.exe" ||
      journal_.network.adapter_name != L"freely-" + Wide(journal_.guard.policy.session_id)) {
    recovery_unknown_ = true;
    std::lock_guard<std::mutex> state(state_mutex_);
    state_.state = "failed"; state_.error = "recoveryFailed"; state_.cleanup_verified = false; state_.recovery_required = true;
    return state_;
  }
  if (journal_.ownership_conflict) {
    recovery_unknown_ = true;
    std::lock_guard<std::mutex> state(state_mutex_);
    state_.state = "failed"; state_.error = "recoveryFailed"; state_.cleanup_verified = false; state_.recovery_required = true;
    return state_;
  }
  if (journal_.process_id != 0) {
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, journal_.process_id);
    if (process != nullptr) {
      FILETIME created{}, exit{}, kernel{}, user{};
      const bool inspected = GetProcessTimes(process, &created, &exit, &kernel, &user) != FALSE;
      const bool same = inspected && created.dwHighDateTime == journal_.process_created.dwHighDateTime &&
          created.dwLowDateTime == journal_.process_created.dwLowDateTime;
      const bool stopped = WaitForSingleObject(process, 0) == WAIT_OBJECT_0;
      CloseHandle(process);
      if (!inspected || (same && !stopped)) {
        recovery_unknown_ = true;
        std::lock_guard<std::mutex> state(state_mutex_);
        state_.state = "failed"; state_.error = "recoveryFailed"; state_.cleanup_verified = false; state_.recovery_required = true;
        return state_;
      }
    } else if (GetLastError() != ERROR_INVALID_PARAMETER) {
      recovery_unknown_ = true;
      std::lock_guard<std::mutex> state(state_mutex_);
      state_.state = "failed"; state_.error = "recoveryFailed"; state_.cleanup_verified = false; state_.recovery_required = true;
      return state_;
    }
  }
  return Fail("recoveryFailed");
}

void TunRuntime::Monitor() {
  std::unique_lock<std::mutex> operation(operation_mutex_, std::try_to_lock);
  if (!operation.owns_lock() || Status().state != "connected") return;
  if (core_ == nullptr || !core_->Alive() || VerifyTunGuard(journal_.guard) != TunGuardError::none ||
      VerifyTunNetwork(journal_.network) != TunNetworkError::none) { Fail("protectionFailure"); return; }
  if (GetTickCount64() - last_probe_ >= 5000) {
    last_probe_ = GetTickCount64();
    if (!core_->VerifyProxyTraffic(proxy_port_) || !SystemProbe(journal_.network)) Fail("connectivityUnverified");
  }
}

}
