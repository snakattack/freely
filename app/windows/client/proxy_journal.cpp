#include "proxy_journal.h"

#include <dpapi.h>
#include <aclapi.h>
#include <sddl.h>
#include <shlobj.h>

#include <array>
#include <cstdint>
#include <cstring>
#include <set>
#include <utility>
#include <vector>

namespace freely::client {
namespace {

constexpr wchar_t kJournalName[] = L"\\proxy-session.dat";
constexpr char kEntropy[] = "Freely-Windows-Client-Proxy-Journal-v1";

struct Buffer {
  std::vector<uint8_t> bytes;
  size_t position = 0;
  bool valid = true;

  void Put(uint32_t value) {
    for (size_t index = 0; index < 4; ++index) {
      bytes.push_back(static_cast<uint8_t>(value >> (index * 8)));
    }
  }

  uint32_t Get() {
    if (position + 4 > bytes.size()) {
      valid = false;
      return 0;
    }
    uint32_t value = 0;
    for (size_t index = 0; index < 4; ++index) {
      value |= static_cast<uint32_t>(bytes[position++]) << (index * 8);
    }
    return value;
  }

  void PutBytes(const std::vector<uint8_t>& input) {
    Put(static_cast<uint32_t>(input.size()));
    bytes.insert(bytes.end(), input.begin(), input.end());
  }

  std::vector<uint8_t> GetBytes() {
    const auto length = Get();
    if (!valid || length > 65536 || position + length > bytes.size()) {
      valid = false;
      return {};
    }
    std::vector<uint8_t> result(bytes.begin() + position, bytes.begin() + position + length);
    position += length;
    return result;
  }

  void PutText(const std::wstring& text) {
    const auto* first = reinterpret_cast<const uint8_t*>(text.data());
    PutBytes(std::vector<uint8_t>(first, first + text.size() * sizeof(wchar_t)));
  }

  std::wstring GetText() {
    const auto data = GetBytes();
    if (!valid || data.size() % sizeof(wchar_t) != 0) {
      valid = false;
      return {};
    }
    std::wstring text(data.size() / sizeof(wchar_t), L'\0');
    if (!data.empty()) std::memcpy(text.data(), data.data(), data.size());
    if (text.find(L'\0') != std::wstring::npos) valid = false;
    return text;
  }
};

void EncodeSnapshot(Buffer* buffer, const WindowsProxySnapshot& snapshot) {
  buffer->Put(snapshot.settings.flags);
  buffer->Put(snapshot.settings.proxy_present ? 1 : 0);
  buffer->PutText(snapshot.settings.proxy);
  buffer->Put(snapshot.settings.bypass_present ? 1 : 0);
  buffer->PutText(snapshot.settings.bypass);
  buffer->Put(snapshot.settings.pac_present ? 1 : 0);
  buffer->PutText(snapshot.settings.pac);
  buffer->Put(static_cast<uint32_t>(snapshot.registry.size()));
  for (const auto& value : snapshot.registry) {
    buffer->PutText(value.name);
    buffer->Put(value.present ? 1 : 0);
    buffer->Put(value.type);
    buffer->PutBytes(value.bytes);
  }
}

bool Bit(Buffer* buffer) {
  const auto value = buffer->Get();
  if (value > 1) buffer->valid = false;
  return value == 1;
}

WindowsProxySnapshot DecodeSnapshot(Buffer* buffer) {
  WindowsProxySnapshot result;
  result.settings.flags = buffer->Get();
  result.settings.proxy_present = Bit(buffer);
  result.settings.proxy = buffer->GetText();
  result.settings.bypass_present = Bit(buffer);
  result.settings.bypass = buffer->GetText();
  result.settings.pac_present = Bit(buffer);
  result.settings.pac = buffer->GetText();
  if (buffer->Get() != 5) {
    buffer->valid = false;
    return result;
  }
  const std::array<std::wstring, 5> names{
      L"ProxyEnable", L"ProxyServer", L"ProxyOverride", L"AutoConfigURL",
      L"AutoDetect"};
  for (const auto& expected : names) {
    ProxyRegistryValue value;
    value.name = buffer->GetText();
    if (value.name != expected) buffer->valid = false;
    value.present = Bit(buffer);
    value.type = buffer->Get();
    value.bytes = buffer->GetBytes();
    if (!value.present && (value.type != 0 || !value.bytes.empty())) buffer->valid = false;
    result.registry.push_back(std::move(value));
  }
  return result;
}

bool Phase(const std::string& phase) {
  const std::set<std::string> phases{
      "prepared", "configValidated", "runtimeStarted", "proxyWriteIntent",
      "modeApplied", "readinessConfirmed", "teardownStarted", "baselineRestored"};
  return phases.count(phase) == 1;
}

bool SafeFile(HANDLE file, DWORD* length) {
  FILE_ATTRIBUTE_TAG_INFO attributes{};
  LARGE_INTEGER size{};
  if (!GetFileInformationByHandleEx(file, FileAttributeTagInfo, &attributes,
                                    sizeof(attributes)) ||
      (attributes.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT |
                                    FILE_ATTRIBUTE_DIRECTORY)) != 0 ||
      !GetFileSizeEx(file, &size) || size.QuadPart < 1 || size.QuadPart > 1024 * 1024) {
    return false;
  }
  *length = static_cast<DWORD>(size.QuadPart);
  return true;
}

bool ProtectedOwner(HANDLE handle) {
  std::wstring current_sid;
  if (!ClientUserSid(&current_sid)) return false;
  PSID user = nullptr;
  PSID system = nullptr;
  if (!ConvertStringSidToSidW(current_sid.c_str(), &user) ||
      !ConvertStringSidToSidW(L"S-1-5-18", &system)) {
    if (user != nullptr) LocalFree(user);
    return false;
  }
  PSID owner = nullptr;
  PACL dacl = nullptr;
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  bool safe = GetSecurityInfo(handle, SE_FILE_OBJECT,
                              OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                              &owner, nullptr, &dacl, nullptr, &descriptor) == ERROR_SUCCESS;
  SECURITY_DESCRIPTOR_CONTROL control = 0;
  DWORD revision = 0;
  safe = safe && owner != nullptr && EqualSid(owner, user) && dacl != nullptr &&
         GetSecurityDescriptorControl(descriptor, &control, &revision) &&
         (control & SE_DACL_PROTECTED) != 0;
  if (safe) {
    for (DWORD index = 0; index < dacl->AceCount; ++index) {
      void* raw = nullptr;
      if (!GetAce(dacl, index, &raw)) {
        safe = false;
        break;
      }
      const auto* header = static_cast<const ACE_HEADER*>(raw);
      if (header->AceType != ACCESS_ALLOWED_ACE_TYPE) {
        safe = false;
        break;
      }
      const auto* ace = static_cast<const ACCESS_ALLOWED_ACE*>(raw);
      auto sid = const_cast<DWORD*>(&ace->SidStart);
      if (!EqualSid(sid, user) && !EqualSid(sid, system)) {
        safe = false;
        break;
      }
    }
  }
  if (descriptor != nullptr) LocalFree(descriptor);
  LocalFree(user);
  LocalFree(system);
  return safe;
}

}

bool ClientUserSid(std::wstring* result) {
  HANDLE token = nullptr;
  if (result == nullptr || !OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
    return false;
  }
  DWORD size = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::vector<uint8_t> bytes(size);
  const bool queried = size > 0 && size < 65536 &&
      GetTokenInformation(token, TokenUser, bytes.data(), size, &size) != FALSE;
  CloseHandle(token);
  if (!queried) return false;
  auto* user = reinterpret_cast<TOKEN_USER*>(bytes.data());
  wchar_t* sid = nullptr;
  if (!ConvertSidToStringSidW(user->User.Sid, &sid)) return false;
  *result = sid;
  LocalFree(sid);
  return true;
}

bool CreateProtectedDirectory(const std::wstring& path) {
  std::wstring sid;
  if (!ClientUserSid(&sid)) return false;
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  const auto sddl = L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;" + sid + L")";
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) return false;
  SECURITY_ATTRIBUTES attributes{};
  attributes.nLength = sizeof(attributes);
  attributes.lpSecurityDescriptor = descriptor;
  const bool created = CreateDirectoryW(path.c_str(), &attributes) != FALSE;
  const DWORD error = GetLastError();
  LocalFree(descriptor);
  if (!created && error != ERROR_ALREADY_EXISTS) return false;
  HANDLE directory = CreateFileW(path.c_str(), READ_CONTROL | FILE_READ_ATTRIBUTES,
                                 FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                                 OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
                                     FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (directory == INVALID_HANDLE_VALUE) return false;
  FILE_ATTRIBUTE_TAG_INFO information{};
  const bool safe = GetFileInformationByHandleEx(directory, FileAttributeTagInfo,
                                                 &information, sizeof(information)) &&
      (information.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0 &&
      (information.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
      ProtectedOwner(directory);
  CloseHandle(directory);
  return safe;
}

bool ClientRecoveryDirectory(std::wstring* result, bool create) {
  if (result == nullptr) return false;
  wchar_t* local = nullptr;
  if (SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DEFAULT, nullptr, &local) != S_OK) {
    return false;
  }
  const std::wstring parent = std::wstring(local) + L"\\FreelyClientRecovery";
  CoTaskMemFree(local);
  const auto directory = parent + L"\\ClientSessions";
  if (create && (!CreateProtectedDirectory(parent) ||
                 !CreateProtectedDirectory(directory))) return false;
  *result = directory;
  return true;
}

bool WriteProxyJournal(const std::wstring& directory, const ProxyJournal& journal) {
  if (!IsSessionId(journal.session_id) || !Phase(journal.phase)) return false;
  Buffer buffer;
  buffer.Put(2);
  buffer.PutText(std::wstring(journal.session_id.begin(), journal.session_id.end()));
  buffer.PutText(std::wstring(journal.phase.begin(), journal.phase.end()));
  buffer.Put(journal.core_pid);
  buffer.Put(journal.core_creation.dwLowDateTime);
  buffer.Put(journal.core_creation.dwHighDateTime);
  buffer.Put(journal.proxy_write_incomplete ? 1 : 0);
  buffer.Put(journal.proxy_restore_incomplete ? 1 : 0);
  buffer.Put(journal.directory_owned ? 1 : 0);
  buffer.Put(journal.directory_volume);
  buffer.Put(journal.directory_index_low);
  buffer.Put(journal.directory_index_high);
  EncodeSnapshot(&buffer, journal.original);
  EncodeSnapshot(&buffer, journal.owned);
  if (buffer.bytes.size() > 512 * 1024) return false;
  DATA_BLOB plain{static_cast<DWORD>(buffer.bytes.size()), buffer.bytes.data()};
  DATA_BLOB entropy{static_cast<DWORD>(sizeof(kEntropy)),
                    reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
  DATA_BLOB encrypted{};
  if (!CryptProtectData(&plain, L"Freely client recovery", &entropy, nullptr, nullptr,
                        CRYPTPROTECT_UI_FORBIDDEN, &encrypted)) return false;
  const auto temporary = directory + L"\\proxy-session.next";
  HANDLE file = CreateFileW(temporary.c_str(), GENERIC_WRITE | FILE_READ_ATTRIBUTES, 0,
                            nullptr, CREATE_NEW, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  bool stored = false;
  if (file != INVALID_HANDLE_VALUE) {
    DWORD count = 0;
    stored = WriteFile(file, encrypted.pbData, encrypted.cbData, &count, nullptr) &&
             count == encrypted.cbData && FlushFileBuffers(file);
    CloseHandle(file);
    if (stored) {
      stored = MoveFileExW(temporary.c_str(), (directory + kJournalName).c_str(),
                           MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
    }
    if (!stored) DeleteFileW(temporary.c_str());
  }
  SecureZeroMemory(buffer.bytes.data(), buffer.bytes.size());
  LocalFree(encrypted.pbData);
  return stored;
}

namespace {

bool DecodeJournal(const std::vector<uint8_t>& encrypted, ProxyJournal* journal) {
  DATA_BLOB input{static_cast<DWORD>(encrypted.size()), const_cast<BYTE*>(encrypted.data())};
  DATA_BLOB entropy{static_cast<DWORD>(sizeof(kEntropy)),
                    reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
  DATA_BLOB plain{};
  if (!CryptUnprotectData(&input, nullptr, &entropy, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &plain)) return false;
  Buffer buffer;
  buffer.bytes.assign(plain.pbData, plain.pbData + plain.cbData);
  SecureZeroMemory(plain.pbData, plain.cbData);
  LocalFree(plain.pbData);
  const uint32_t version = buffer.Get();
  if (version != 1 && version != 2) {
    SecureZeroMemory(buffer.bytes.data(), buffer.bytes.size());
    return false;
  }
  const auto session = buffer.GetText();
  const auto phase = buffer.GetText();
  ProxyJournal parsed;
  for (const auto character : session) {
    if (character > 127) buffer.valid = false;
    parsed.session_id.push_back(static_cast<char>(character));
  }
  for (const auto character : phase) {
    if (character > 127) buffer.valid = false;
    parsed.phase.push_back(static_cast<char>(character));
  }
  parsed.core_pid = buffer.Get();
  parsed.core_creation.dwLowDateTime = buffer.Get();
  parsed.core_creation.dwHighDateTime = buffer.Get();
  parsed.proxy_write_incomplete = Bit(&buffer);
  if (version == 2) parsed.proxy_restore_incomplete = Bit(&buffer);
  parsed.directory_owned = Bit(&buffer);
  parsed.directory_volume = buffer.Get();
  parsed.directory_index_low = buffer.Get();
  parsed.directory_index_high = buffer.Get();
  parsed.original = DecodeSnapshot(&buffer);
  parsed.owned = DecodeSnapshot(&buffer);
  const bool valid = buffer.valid && buffer.position == buffer.bytes.size() &&
          IsSessionId(parsed.session_id) && Phase(parsed.phase) &&
          (!parsed.proxy_restore_incomplete || parsed.phase == "teardownStarted");
  SecureZeroMemory(buffer.bytes.data(), buffer.bytes.size());
  if (!valid) return false;
  *journal = std::move(parsed);
  return true;
}



bool ReadJournalFile(const std::wstring& path, ProxyJournal* journal,
                     bool* present, HANDLE* retained = nullptr) {
  *present = false;
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ | (retained == nullptr ? 0 : DELETE),
                            FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                            FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    const DWORD error = GetLastError();
    return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
  }
  *present = true;
  DWORD length = 0;
  bool valid = SafeFile(file, &length);
  std::vector<uint8_t> encrypted(length);
  DWORD count = 0;
  valid = valid && ReadFile(file, encrypted.data(), length, &count, nullptr) && count == length;
  valid = valid && DecodeJournal(encrypted, journal);
  if (valid && retained != nullptr) *retained = file;
  else CloseHandle(file);
  return valid;
}

bool RelatedIntent(const ProxyJournal& stable, const ProxyJournal& pending) {
  if (stable.session_id != pending.session_id || !(stable.original == pending.original) ||
      !ProxyJournalTransition(stable.phase, pending.phase)) return false;
  if (pending.proxy_restore_incomplete && !(stable.owned == pending.owned)) return false;
  if (stable.core_pid != 0 &&
      (stable.core_pid != pending.core_pid ||
       stable.core_creation.dwLowDateTime != pending.core_creation.dwLowDateTime ||
       stable.core_creation.dwHighDateTime != pending.core_creation.dwHighDateTime)) return false;
  if (stable.directory_owned &&
      (!pending.directory_owned || stable.directory_volume != pending.directory_volume ||
       stable.directory_index_low != pending.directory_index_low ||
       stable.directory_index_high != pending.directory_index_high)) return false;
  return true;
}

}

bool ReadProxyJournal(const std::wstring& directory, ProxyJournal* journal,
                      bool* present) {
  if (journal == nullptr || present == nullptr) return false;
  ProxyJournal stable;
  ProxyJournal pending;
  bool stable_present = false;
  bool pending_present = false;
  HANDLE pending_handle = nullptr;
  if (!ReadJournalFile(directory + kJournalName, &stable, &stable_present) ||
      !ReadJournalFile(directory + L"\\proxy-session.next", &pending, &pending_present,
                        &pending_handle)) {
    *present = true;
    return false;
  }
  *present = stable_present || pending_present;
  if (!pending_present) {
    if (stable_present) *journal = std::move(stable);
    return true;
  }
  const bool related = stable_present ? RelatedIntent(stable, pending)
      : pending.phase == "prepared" && pending.core_pid == 0 &&
        !pending.directory_owned && !pending.proxy_write_incomplete &&
        !pending.proxy_restore_incomplete &&
        pending.original == pending.owned;
  FILE_DISPOSITION_INFO disposition{};
  disposition.DeleteFile = TRUE;
  const bool removed = related &&
      SetFileInformationByHandle(pending_handle, FileDispositionInfo, &disposition,
                                  sizeof(disposition)) != FALSE;
  CloseHandle(pending_handle);
  if (!removed || !WriteProxyJournal(directory, pending)) return false;
  *journal = std::move(pending);
  return true;
}

bool DeleteProxyJournal(const std::wstring& directory) {
  if (DeleteFileW((directory + kJournalName).c_str())) return true;
  return GetLastError() == ERROR_FILE_NOT_FOUND;
}

}
