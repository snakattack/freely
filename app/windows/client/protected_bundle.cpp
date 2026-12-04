#include "protected_bundle.h"

#include <aclapi.h>
#include <shlobj.h>

#include <array>

namespace freely::client {
namespace {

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
      installer.data(), &size, domain.data(), &domain_size, &use) &&
      EqualSid(sid, installer.data());
}

bool ProtectedHandle(HANDLE handle) {
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  PSID owner = nullptr;
  PACL acl = nullptr;
  if (GetSecurityInfo(handle, SE_FILE_OBJECT,
      OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
      &owner, nullptr, &acl, nullptr, &descriptor) != ERROR_SUCCESS) return false;
  bool valid = TrustedSid(owner) && acl != nullptr;
  constexpr DWORD writable = GENERIC_ALL | GENERIC_WRITE | WRITE_DAC |
      WRITE_OWNER | DELETE | FILE_WRITE_DATA | FILE_APPEND_DATA |
      FILE_WRITE_EA | FILE_WRITE_ATTRIBUTES | FILE_DELETE_CHILD;
  for (DWORD index = 0; valid && index < acl->AceCount; ++index) {
    void* raw = nullptr;
    if (!GetAce(acl, index, &raw)) { valid = false; break; }
    const auto* header = static_cast<ACE_HEADER*>(raw);
    if ((header->AceFlags & INHERIT_ONLY_ACE) != 0) continue;
    if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
      const auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
      if ((ace->Mask & writable) != 0 &&
          !TrustedSid(const_cast<DWORD*>(&ace->SidStart))) valid = false;
    } else if (header->AceType != ACCESS_DENIED_ACE_TYPE) valid = false;
  }
  LocalFree(descriptor);
  return valid;
}

}

ProtectedBundle::~ProtectedBundle() {
  for (const auto handle : handles_) CloseHandle(handle);
}

bool ProtectedBundle::Lock(const std::wstring& path, bool directory, bool enforce_acl) {
  const HANDLE handle = CreateFileW(path.c_str(), READ_CONTROL | FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ, nullptr, OPEN_EXISTING,
      FILE_FLAG_OPEN_REPARSE_POINT | (directory ? FILE_FLAG_BACKUP_SEMANTICS : 0), nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;
  FILE_ATTRIBUTE_TAG_INFO info{};
  const bool valid = GetFileInformationByHandleEx(handle, FileAttributeTagInfo,
      &info, sizeof(info)) && (info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0 &&
      (((info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) == directory) &&
      (!enforce_acl || ProtectedHandle(handle));
  if (!valid) { CloseHandle(handle); return false; }
  handles_.push_back(handle);
  return true;
}

bool ProtectedBundle::LockLibraries(const std::wstring& directory) {
  WIN32_FIND_DATAW item{};
  const HANDLE search = FindFirstFileW((directory + L"\\*.dll").c_str(), &item);
  if (search == INVALID_HANDLE_VALUE) return GetLastError() == ERROR_FILE_NOT_FOUND;
  bool valid = true;
  do {
    if ((item.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT |
                                 FILE_ATTRIBUTE_DIRECTORY)) != 0 ||
        !Lock(directory + L"\\" + item.cFileName, false)) { valid = false; break; }
  } while (FindNextFileW(search, &item));
  if (valid) valid = GetLastError() == ERROR_NO_MORE_FILES;
  FindClose(search);
  return valid;
}

bool ProtectedBundle::Open(const std::wstring& module_name) {
  if (!handles_.empty()) return false;
  wchar_t* folder = nullptr;
  if (SHGetKnownFolderPath(FOLDERID_ProgramFiles, KF_FLAG_DEFAULT, nullptr, &folder) != S_OK) {
    return false;
  }
  const std::wstring program_files(folder);
  CoTaskMemFree(folder);
  root_ = program_files + L"\\Freely\\client";
  std::array<wchar_t, 32768> module{};
  const DWORD length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
  if (length == 0 || length >= module.size() ||
      _wcsicmp(module.data(), (root_ + L"\\" + module_name).c_str()) != 0) return false;
  if (program_files.size() < 3 || program_files[1] != L':' || program_files[2] != L'\\') {
    return false;
  }
  if (!Lock(program_files.substr(0, 3), true, false)) return false;
  for (size_t index = 3; index < program_files.size(); ++index) {
    if (program_files[index] == L'\\' && !Lock(program_files.substr(0, index), true, false)) {
      return false;
    }
  }
  if (!Lock(program_files, true) || !Lock(program_files + L"\\Freely", true) ||
      !Lock(root_, true) || !Lock(root_ + L"\\client_xray", true)) return false;
  for (const auto* file : {L"freely.exe", L"freely_proxy_guardian.exe",
                          L"client_xray\\xray.exe", L"client_xray\\wintun.dll"}) {
    if (!Lock(root_ + L"\\" + file, false)) return false;
  }
  return LockLibraries(root_) && LockLibraries(root_ + L"\\client_xray");
}

bool ProtectedBundle::MatchesProcess(HANDLE process, const std::wstring& file_name) const {
  if (process == nullptr || WaitForSingleObject(process, 0) != WAIT_TIMEOUT) return false;
  FILETIME created{}, exited{}, kernel{}, user{};
  if (!GetProcessTimes(process, &created, &exited, &kernel, &user) ||
      (created.dwLowDateTime == 0 && created.dwHighDateTime == 0)) return false;
  std::array<wchar_t, 32768> image{};
  DWORD length = static_cast<DWORD>(image.size());
  return QueryFullProcessImageNameW(process, 0, image.data(), &length) &&
      _wcsicmp(image.data(), (root_ + L"\\" + file_name).c_str()) == 0;
}

}
