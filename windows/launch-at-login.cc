// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#include "windows/launch-at-login.h"

#include <windows.h>
#include <shellapi.h>

#include <string>

#include "absl/cleanup/cleanup.h"

#ifdef OKT_STORE_BUILD
#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.Foundation.h>

#include <optional>
#include <thread>
#endif

namespace okeytre::win {

#ifdef OKT_STORE_BUILD
namespace {

using winrt::Windows::ApplicationModel::StartupTask;
using winrt::Windows::ApplicationModel::StartupTaskState;

// Must match the TaskId of <uap5:StartupTask> in windows/msix/AppxManifest.xml.in.
constexpr wchar_t kStartupTaskId[] = L"OKeyTreStartupTask";

// Runs `fn` on a short-lived multithreaded-apartment thread and waits for it.
// The UI thread is a single-threaded apartment, where blocking on a WinRT
// async operation is not allowed. Exceptions from `fn` are swallowed; callers
// detect failure through the values `fn` leaves unset.
template <typename Fn>
void RunOnMtaThread(Fn&& fn) {
  std::thread worker([&fn] {
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
    } catch (...) {
      return;
    }
    try {
      fn();
    } catch (...) {
    }
    winrt::uninit_apartment();
  });
  worker.join();
}

bool IsOnState(StartupTaskState state) {
  return state == StartupTaskState::Enabled ||
         state == StartupTaskState::EnabledByPolicy;
}

void OpenStartupAppsSettings() {
  ShellExecuteW(nullptr, L"open", L"ms-settings:startupapps", nullptr, nullptr,
                SW_SHOWNORMAL);
}

}  // namespace
#else
namespace {

constexpr wchar_t kRunSubKey[] =
    LR"(Software\Microsoft\Windows\CurrentVersion\Run)";
constexpr wchar_t kRunValueName[] = L"OKeyTre";

std::wstring GetCurrentExecutableQuotedPath() {
  std::wstring buf(MAX_PATH, L'\0');
  while (true) {
    const DWORD len =
        GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
    if (len == 0) return {};
    if (len < buf.size() - 1) {
      buf.resize(len);
      break;
    }
    buf.resize(buf.size() * 2);
  }
  return L"\"" + buf + L"\"";
}

}  // namespace
#endif  // OKT_STORE_BUILD

LaunchAtLoginManager::LaunchAtLoginManager(SettingsStore& settings)
    : settings_(settings) {
  Refresh();
}

void LaunchAtLoginManager::Refresh() {
#ifdef OKT_STORE_BUILD
  std::optional<StartupTaskState> state;
  RunOnMtaThread(
      [&] { state = StartupTask::GetAsync(kStartupTaskId).get().State(); });
  cached_enabled_ = state.has_value() && IsOnState(*state);
#endif
}

bool LaunchAtLoginManager::IsEnabled() const {
#ifdef OKT_STORE_BUILD
  return cached_enabled_;
#else
  HKEY hkey = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kRunSubKey, 0, KEY_READ, &hkey) !=
      ERROR_SUCCESS) {
    return false;
  }
  const auto close_key = absl::MakeCleanup([hkey]() { RegCloseKey(hkey); });
  DWORD type = 0;
  DWORD cb_data = 0;
  const LONG rc =
      RegQueryValueExW(hkey, kRunValueName, nullptr, &type, nullptr, &cb_data);
  return rc == ERROR_SUCCESS && type == REG_SZ && cb_data > sizeof(wchar_t);
#endif
}

bool LaunchAtLoginManager::SetEnabled(bool enabled) {
  settings_.SetHasConfiguredLaunchAtLogin(true);
#ifdef OKT_STORE_BUILD
  std::optional<StartupTaskState> state;
  RunOnMtaThread([&] {
    StartupTask task = StartupTask::GetAsync(kStartupTaskId).get();
    StartupTaskState current = task.State();
    if (enabled && current == StartupTaskState::Disabled) {
      // Packaged desktop apps are enabled without a consent prompt.
      current = task.RequestEnableAsync().get();
    } else if (!enabled && current == StartupTaskState::Enabled) {
      task.Disable();
      current = task.State();
    }
    state = current;
  });
  cached_enabled_ = state.has_value() && IsOnState(*state);
  if (cached_enabled_ != enabled) {
    // DisabledByUser / DisabledByPolicy / EnabledByPolicy can only be changed
    // from Windows Settings (or by an administrator).
    OpenStartupAppsSettings();
    return false;
  }
  return true;
#else
  HKEY hkey = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kRunSubKey, 0, nullptr, 0, KEY_WRITE,
                      nullptr, &hkey, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const auto close_key = absl::MakeCleanup([hkey]() { RegCloseKey(hkey); });

  LONG rc = ERROR_SUCCESS;
  if (enabled) {
    const std::wstring cmd = GetCurrentExecutableQuotedPath();
    if (cmd.empty()) return false;

    const DWORD cb = static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t));
    rc = RegSetValueExW(hkey, kRunValueName, 0, REG_SZ,
                        reinterpret_cast<const BYTE*>(cmd.c_str()), cb);
  } else {
    rc = RegDeleteValueW(hkey, kRunValueName);
    if (rc == ERROR_FILE_NOT_FOUND) rc = ERROR_SUCCESS;
  }

  return rc == ERROR_SUCCESS;
#endif
}

void LaunchAtLoginManager::EnableByDefaultIfNeeded() {
  if (settings_.GetHasConfiguredLaunchAtLogin()) return;
#ifdef OKT_STORE_BUILD
  settings_.SetHasConfiguredLaunchAtLogin(true);
#else
  if (IsEnabled()) {
    settings_.SetHasConfiguredLaunchAtLogin(true);
    return;
  }
  SetEnabled(true);
#endif
}

}  // namespace okeytre::win
