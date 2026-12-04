#ifndef FREELY_TUN_JOURNAL_H
#define FREELY_TUN_JOURNAL_H

#include <winsock2.h>
#include <windows.h>

#include <cstdint>
#include <string>

#include "tun_guard.h"
#include "tun_network.h"

namespace freely::client {

enum class TunPhase : uint32_t {
  prepared, guard_applied, config_validated, runtime_started, mode_applied,
  readiness_confirmed, teardown_started, baseline_restored, guard_removed, complete
};
enum class TunJournalError { none, invalid_record, permission, conflict, unavailable, corrupt };

struct TunJournalRecord {
  uint64_t generation = 0;
  std::wstring initiating_sid;
  TunPhase phase = TunPhase::prepared;
  bool ownership_conflict = false;
  TunGuardPlan guard;
  TunNetworkPlan network;
  DWORD process_id = 0;
  FILETIME process_created{};
  std::wstring stage_directory;
};

TunJournalError WriteTunJournal(const std::wstring& path, const TunJournalRecord& record);
TunJournalError ReadTunJournal(const std::wstring& path, TunJournalRecord* record);
TunJournalError RecoverTunJournal(const std::wstring& path, const std::wstring& initiating_sid, TunJournalRecord* record);
TunJournalError DeleteTunJournal(const std::wstring& path, const TunJournalRecord& record);
bool IsProtectedTunPath(const std::wstring& path, bool private_file);

}

#endif
