// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#ifndef OKEYTRE_WINDOWS_LAUNCH_AT_LOGIN_H_
#define OKEYTRE_WINDOWS_LAUNCH_AT_LOGIN_H_

#include "windows/settings-store.h"

namespace okeytre::win {

// Manages launching OKeyTre when the user signs in.
//
// Direct-download builds use the per-user login item under
// HKCU\Software\Microsoft\Windows\CurrentVersion\Run ("OKeyTre").
//
// Microsoft Store (MSIX) builds use the package's `<uap5:StartupTask>`
// ("OKeyTreStartupTask") through the WinRT StartupTask API. Querying it is
// comparatively slow, so its state is cached: call Refresh() before showing
// UI that displays IsEnabled(), since the user can change it from Windows
// Settings > Apps > Startup at any time.
class LaunchAtLoginManager {
 public:
  explicit LaunchAtLoginManager(SettingsStore& settings);

  bool IsEnabled() const;

  // Returns true if the login item now matches `enabled`. In Store builds, if
  // Windows does not let the app change it (the user or a policy turned it
  // off), opens Settings > Apps > Startup and returns false.
  bool SetEnabled(bool enabled);

  // Re-reads the startup state from Windows. No-op for direct-download
  // builds, whose IsEnabled() always reads the registry.
  void Refresh();

  // Enables Launch at Login once on first install if the user has not
  // previously configured it.
  void EnableByDefaultIfNeeded();

 private:
  SettingsStore& settings_;
  bool cached_enabled_ = false;  // Store builds only.
};

}  // namespace okeytre::win

#endif  // OKEYTRE_WINDOWS_LAUNCH_AT_LOGIN_H_
