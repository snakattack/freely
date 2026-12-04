#ifndef FREELY_PROXY_JOURNAL_H
#define FREELY_PROXY_JOURNAL_H

#include <windows.h>

#include <string>

#include "proxy_settings.h"

namespace freely::client {

struct ProxyJournal {
  std::string session_id;
  std::string phase;
  WindowsProxySnapshot original;
  WindowsProxySnapshot owned;
  DWORD core_pid = 0;
  FILETIME core_creation{};
  bool proxy_write_incomplete = false;
  bool proxy_restore_incomplete = false;
  bool directory_owned = false;
  DWORD directory_volume = 0;
  DWORD directory_index_low = 0;
  DWORD directory_index_high = 0;
};

bool ClientUserSid(std::wstring* result);
bool ClientRecoveryDirectory(std::wstring* result, bool create);
bool CreateProtectedDirectory(const std::wstring& path);
bool WriteProxyJournal(const std::wstring& directory, const ProxyJournal& journal);
bool ReadProxyJournal(const std::wstring& directory, ProxyJournal* journal,
                      bool* present);
bool DeleteProxyJournal(const std::wstring& directory);

}

#endif
