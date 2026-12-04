#include "tun_journal.h"

#include <aclapi.h>
#include <sddl.h>
#include <wincrypt.h>

#include <algorithm>
#include <cstring>
#include <limits>
#include <vector>

#include "client_contract.h"

namespace freely::client {
namespace {

constexpr uint32_t kMagic = 0x4e555446;
constexpr uint32_t kVersion = 1;
constexpr size_t kLimit = 65536;

struct Handle {
  HANDLE value = INVALID_HANDLE_VALUE;
  ~Handle() { if (value != INVALID_HANDLE_VALUE) CloseHandle(value); }
};

struct Writer {
  std::vector<uint8_t> bytes;
  template <typename T> void Value(const T& value) {
    const auto* data = reinterpret_cast<const uint8_t*>(&value);
    bytes.insert(bytes.end(), data, data + sizeof(T));
  }
  void Text(const std::string& text) {
    Value(static_cast<uint32_t>(text.size()));
    bytes.insert(bytes.end(), text.begin(), text.end());
  }
  void Wide(const std::wstring& text) {
    Value(static_cast<uint32_t>(text.size()));
    const auto* data = reinterpret_cast<const uint8_t*>(text.data());
    bytes.insert(bytes.end(), data, data + text.size() * sizeof(wchar_t));
  }
};

struct Reader {
  const uint8_t* data = nullptr;
  size_t remaining = 0;
  template <typename T> bool Value(T* result) {
    if (remaining < sizeof(T)) return false;
    std::memcpy(result, data, sizeof(T));
    data += sizeof(T);
    remaining -= sizeof(T);
    return true;
  }
  bool Text(std::string* result, uint32_t limit) {
    uint32_t count = 0;
    if (!Value(&count) || count > limit || remaining < count) return false;
    result->assign(reinterpret_cast<const char*>(data), count);
    data += count; remaining -= count;
    return result->find('\0') == std::string::npos;
  }
  bool Wide(std::wstring* result, uint32_t limit) {
    uint32_t count = 0;
    if (!Value(&count) || count > limit || remaining < static_cast<size_t>(count) * sizeof(wchar_t)) return false;
    result->resize(count);
    std::memcpy(result->data(), data, static_cast<size_t>(count) * sizeof(wchar_t));
    data += static_cast<size_t>(count) * sizeof(wchar_t);
    remaining -= static_cast<size_t>(count) * sizeof(wchar_t);
    return result->find(L'\0') == std::wstring::npos;
  }
};

bool TrustedPrincipal(PSID sid) {
  if (sid == nullptr || !IsValidSid(sid)) return false;
  if (IsWellKnownSid(sid, WinLocalSystemSid) || IsWellKnownSid(sid, WinBuiltinAdministratorsSid)) return true;
  PSID installer = nullptr;
  if (!ConvertStringSidToSidW(L"S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464", &installer)) return false;
  const bool matches = EqualSid(sid, installer) != FALSE;
  LocalFree(installer);
  return matches;
}

bool Valid(const TunJournalRecord& record) {
  return record.generation > 0 && record.generation <= static_cast<uint64_t>(std::numeric_limits<int64_t>::max()) &&
      IsSessionId(record.guard.policy.session_id) && !record.initiating_sid.empty() &&
      record.initiating_sid.size() <= 184 && record.initiating_sid.rfind(L"S-1-", 0) == 0 &&
      static_cast<uint32_t>(record.phase) <= static_cast<uint32_t>(TunPhase::complete) &&
      (!record.ownership_conflict || record.phase < TunPhase::guard_removed) &&
      record.guard.filters.size() <= 64 && !record.stage_directory.empty() &&
      record.stage_directory.size() < 32760 && record.guard.policy.endpoint.size() < 128 &&
      record.guard.policy.protected_image.size() < 32760 && record.network.routes.size() <= 8 &&
      record.network.addresses.size() <= 4 && record.network.original_dns.size() <= 4096 &&
      record.network.owned_dns == L"1.1.1.1" && record.network.original_dns_v6.empty() &&
      record.network.owned_dns_v6 == L"2606:4700:4700::1111";
}

std::vector<uint8_t> Encode(const TunJournalRecord& record) {
  Writer output;
  output.Value(kMagic); output.Value(kVersion); output.Value(record.generation);
  output.Wide(record.initiating_sid); output.Value(record.phase);
  output.Value(static_cast<uint8_t>(record.ownership_conflict ? 1 : 0));
  output.Text(record.guard.policy.session_id); output.Wide(record.guard.policy.protected_image);
  output.Text(record.guard.policy.endpoint); output.Value(record.guard.policy.endpoint_port);
  output.Value(record.guard.policy.physical_luid); output.Value(record.guard.policy.tun_luid);
  output.Value(record.guard.provider); output.Value(record.guard.sublayer);
  output.Value(static_cast<uint32_t>(record.guard.filters.size()));
  for (const auto& key : record.guard.filters) output.Value(key);
  output.Value(record.network.adapter_guid); output.Value(record.network.adapter_luid);
  output.Wide(record.network.adapter_name); output.Wide(record.network.original_dns); output.Wide(record.network.owned_dns);
  output.Wide(record.network.original_dns_v6); output.Wide(record.network.owned_dns_v6);
  output.Value(static_cast<uint32_t>(record.network.routes.size()));
  for (const auto& route : record.network.routes) output.Value(route);
  output.Value(static_cast<uint32_t>(record.network.addresses.size()));
  for (const auto& address : record.network.addresses) output.Value(address);
  output.Value(record.process_id); output.Value(record.process_created); output.Wide(record.stage_directory);
  return output.bytes;
}

bool Decode(const uint8_t* bytes, size_t count, TunJournalRecord* result) {
  Reader input{bytes, count};
  uint32_t magic = 0; uint32_t version = 0; uint32_t records = 0;
  uint8_t ownership_conflict = 0;
  TunJournalRecord record;
  if (!input.Value(&magic) || magic != kMagic || !input.Value(&version) || version != kVersion ||
      !input.Value(&record.generation) || !input.Wide(&record.initiating_sid, 184) || !input.Value(&record.phase) || !input.Value(&ownership_conflict) || ownership_conflict > 1 ||
      !input.Text(&record.guard.policy.session_id, 32) || !input.Wide(&record.guard.policy.protected_image, 32759) ||
      !input.Text(&record.guard.policy.endpoint, 127) || !input.Value(&record.guard.policy.endpoint_port) ||
      !input.Value(&record.guard.policy.physical_luid) || !input.Value(&record.guard.policy.tun_luid) ||
      !input.Value(&record.guard.provider) || !input.Value(&record.guard.sublayer) || !input.Value(&records) || records > 64) return false;
  record.ownership_conflict = ownership_conflict != 0;
  record.guard.filters.resize(records);
  for (auto& key : record.guard.filters) if (!input.Value(&key)) return false;
  if (!input.Value(&record.network.adapter_guid) || !input.Value(&record.network.adapter_luid) ||
      !input.Wide(&record.network.adapter_name, 128) || !input.Wide(&record.network.original_dns, 4096) ||
      !input.Wide(&record.network.owned_dns, 4096) || !input.Wide(&record.network.original_dns_v6, 4096) ||
      !input.Wide(&record.network.owned_dns_v6, 4096) || !input.Value(&records) || records > 8) return false;
  record.network.routes.resize(records);
  for (auto& route : record.network.routes) if (!input.Value(&route)) return false;
  if (!input.Value(&records) || records > 4) return false;
  record.network.addresses.resize(records);
  for (auto& address : record.network.addresses) if (!input.Value(&address)) return false;
  if (!input.Value(&record.process_id) || !input.Value(&record.process_created) ||
      !input.Wide(&record.stage_directory, 32759) || input.remaining != 0 || !Valid(record)) return false;
  *result = std::move(record);
  return true;
}

}

bool IsProtectedTunPath(const std::wstring& path, bool private_file) {
  if (path.size() < 4 || path.size() >= 32760 || path[1] != L':' || path[2] != L'\\' ||
      path.find(L'\0') != std::wstring::npos || path.find(L"..") != std::wstring::npos) return false;
  std::wstring current = path;
  bool first = true;
  for (;;) {
    const DWORD attributes = GetFileAttributesW(current.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return false;
    PACL acl = nullptr; PSID owner = nullptr; PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (GetNamedSecurityInfoW(current.data(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | OWNER_SECURITY_INFORMATION,
        &owner, nullptr, &acl, nullptr, &descriptor) != ERROR_SUCCESS || acl == nullptr || descriptor == nullptr) {
      if (descriptor != nullptr) LocalFree(descriptor);
      return false;
    }
    bool valid = TrustedPrincipal(owner);
    for (DWORD index = 0; valid && index < acl->AceCount; ++index) {
      void* entry = nullptr;
      if (!GetAce(acl, index, &entry)) { valid = false; break; }
      const auto* header = static_cast<ACE_HEADER*>(entry);
      if ((header->AceFlags & INHERIT_ONLY_ACE) != 0 || header->AceType == ACCESS_DENIED_ACE_TYPE) continue;
      if (header->AceType != ACCESS_ALLOWED_ACE_TYPE) { valid = false; break; }
      const auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(entry);
      auto* sid = const_cast<DWORD*>(&ace->SidStart);
      const DWORD access = FILE_WRITE_DATA | FILE_APPEND_DATA | FILE_WRITE_EA | FILE_WRITE_ATTRIBUTES |
          FILE_DELETE_CHILD | DELETE | WRITE_DAC | WRITE_OWNER | GENERIC_WRITE | GENERIC_ALL |
          ((first && private_file) ? FILE_READ_DATA | FILE_EXECUTE | GENERIC_READ | GENERIC_EXECUTE : 0);
      if ((ace->Mask & access) != 0 && !TrustedPrincipal(sid)) valid = false;
    }
    LocalFree(descriptor);
    if (!valid) return false;
    const auto separator = current.find_last_of(L'\\');
    if (separator == std::wstring::npos || separator <= 2) break;
    current.resize(separator); first = false;
  }
  return true;
}

TunJournalError WriteTunJournal(const std::wstring& path, const TunJournalRecord& record) {
  if (!Valid(record)) return TunJournalError::invalid_record;
  const auto separator = path.find_last_of(L'\\');
  if (separator == std::wstring::npos || !IsProtectedTunPath(path.substr(0, separator), true)) return TunJournalError::permission;
  const DWORD existing = GetFileAttributesW(path.c_str());
  if (existing != INVALID_FILE_ATTRIBUTES && !IsProtectedTunPath(path, true)) return TunJournalError::conflict;
  if (existing == INVALID_FILE_ATTRIBUTES && GetLastError() != ERROR_FILE_NOT_FOUND) return TunJournalError::permission;
  auto plain = Encode(record);
  if (plain.size() > kLimit) return TunJournalError::invalid_record;
  DATA_BLOB input{static_cast<DWORD>(plain.size()), plain.data()}; DATA_BLOB encrypted{};
  const bool protected_data = CryptProtectData(&input, L"Freely TUN recovery", nullptr, nullptr, nullptr,
      CRYPTPROTECT_LOCAL_MACHINE | CRYPTPROTECT_UI_FORBIDDEN, &encrypted) != FALSE;
  SecureZeroMemory(plain.data(), plain.size());
  if (!protected_data) return TunJournalError::unavailable;
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)", SDDL_REVISION_1,
      &descriptor, nullptr)) { LocalFree(encrypted.pbData); return TunJournalError::permission; }
  SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
  const std::wstring temporary = path + L".new";
  Handle file;
  file.value = CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, &attributes, CREATE_NEW,
      FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  LocalFree(descriptor);
  if (file.value == INVALID_HANDLE_VALUE) { LocalFree(encrypted.pbData); return TunJournalError::conflict; }
  DWORD written = 0;
  const bool saved = WriteFile(file.value, encrypted.pbData, encrypted.cbData, &written, nullptr) &&
      written == encrypted.cbData && FlushFileBuffers(file.value);
  LocalFree(encrypted.pbData);
  CloseHandle(file.value); file.value = INVALID_HANDLE_VALUE;
  if (!saved) return TunJournalError::unavailable;
  if (!MoveFileExW(temporary.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return TunJournalError::unavailable;
  return IsProtectedTunPath(path, true) ? TunJournalError::none : TunJournalError::permission;
}

TunJournalError ReadTunJournal(const std::wstring& path, TunJournalRecord* record) {
  if (record == nullptr || !IsProtectedTunPath(path, true)) return TunJournalError::permission;
  Handle file;
  file.value = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
      FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (file.value == INVALID_HANDLE_VALUE) return TunJournalError::unavailable;
  LARGE_INTEGER length{};
  if (!GetFileSizeEx(file.value, &length) || length.QuadPart <= 0 || length.QuadPart > static_cast<int64_t>(kLimit + 4096)) return TunJournalError::corrupt;
  std::vector<uint8_t> encrypted(static_cast<size_t>(length.QuadPart)); DWORD read = 0;
  if (!ReadFile(file.value, encrypted.data(), static_cast<DWORD>(encrypted.size()), &read, nullptr) || read != encrypted.size()) return TunJournalError::unavailable;
  DATA_BLOB input{static_cast<DWORD>(encrypted.size()), encrypted.data()}; DATA_BLOB plain{};
  if (!CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &plain)) return TunJournalError::corrupt;
  const bool decoded = plain.cbData <= kLimit && Decode(plain.pbData, plain.cbData, record);
  SecureZeroMemory(plain.pbData, plain.cbData); LocalFree(plain.pbData);
  return decoded ? TunJournalError::none : TunJournalError::corrupt;
}

TunJournalError RecoverTunJournal(const std::wstring& path, const std::wstring& initiating_sid,
                                 TunJournalRecord* record) {
  if (record == nullptr) return TunJournalError::invalid_record;
  const std::wstring temporary = path + L".new";
  const DWORD pending = GetFileAttributesW(temporary.c_str());
  if (pending != INVALID_FILE_ATTRIBUTES) {
    TunJournalRecord next;
    auto status = ReadTunJournal(temporary, &next);
    if (status != TunJournalError::none || next.initiating_sid != initiating_sid) return TunJournalError::conflict;
    const DWORD existing = GetFileAttributesW(path.c_str());
    if (existing != INVALID_FILE_ATTRIBUTES) {
      TunJournalRecord previous;
      status = ReadTunJournal(path, &previous);
      if (status != TunJournalError::none || previous.initiating_sid != initiating_sid ||
          previous.generation != next.generation || previous.guard.policy.session_id != next.guard.policy.session_id ||
          static_cast<uint32_t>(previous.phase) > static_cast<uint32_t>(next.phase)) return TunJournalError::conflict;
    } else if (GetLastError() != ERROR_FILE_NOT_FOUND) return TunJournalError::permission;
    if (!MoveFileExW(temporary.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return TunJournalError::unavailable;
  } else if (GetLastError() != ERROR_FILE_NOT_FOUND) return TunJournalError::permission;
  const auto status = ReadTunJournal(path, record);
  return status == TunJournalError::none && record->initiating_sid != initiating_sid ? TunJournalError::conflict : status;
}

TunJournalError DeleteTunJournal(const std::wstring& path, const TunJournalRecord& record) {
  if (record.phase != TunPhase::complete) return TunJournalError::invalid_record;
  TunJournalRecord current;
  const auto status = ReadTunJournal(path, &current);
  if (status != TunJournalError::none || current.guard.policy.session_id != record.guard.policy.session_id ||
      current.generation != record.generation || current.initiating_sid != record.initiating_sid ||
      current.phase != TunPhase::complete) return TunJournalError::conflict;
  return DeleteFileW(path.c_str()) ? TunJournalError::none : TunJournalError::unavailable;
}

}
