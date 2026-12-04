#include "proxy_guardian.h"

#include <cwchar>
#include <limits>
#include <string>

int wmain(int argc, wchar_t** argv) {
  if (argc != 7 || std::wstring(argv[1]) != L"--pipe" ||
      std::wstring(argv[3]) != L"--parent-pid" ||
      std::wstring(argv[5]) != L"--parent-created") return 1;
  wchar_t* end = nullptr;
  const auto parent = std::wcstoul(argv[4], &end, 10);
  if (end == argv[4] || *end != L'\0' || parent == 0 ||
      parent > std::numeric_limits<DWORD>::max()) return 1;
  const auto created = std::wcstoull(argv[6], &end, 10);
  if (end == argv[6] || *end != L'\0' || created == 0) return 1;
  return freely::client::RunProxyGuardian(argv[2], static_cast<DWORD>(parent), created);
}
