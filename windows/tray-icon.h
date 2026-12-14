// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#ifndef OKEYTRE_WINDOWS_TRAY_ICON_H_
#define OKEYTRE_WINDOWS_TRAY_ICON_H_

#include <windows.h>

#include <optional>
#include <string>

#include "windows/localization.h"
#include "windows/settings-store.h"
#include "windows/ui-theme.h"
#include "windows/update-parser.h"

namespace okeytre::win {

struct TrayState {
  std::wstring keyboard_name;
  std::optional<UpdateRelease> visible_update;
  InputStyle style = InputStyle::kTelex;
  AppLanguage language = AppLanguage::kSystem;
  bool restore_invalid_words = true;
  bool launch_at_login = false;
  bool is_english_keyboard = true;
};

class TrayDelegate {
 public:
  virtual ~TrayDelegate() = default;
  // Called right before the context menu is shown, so the delegate can push
  // fresh state (for example, settings changed outside the app) via Update().
  virtual void OnTrayMenuWillOpen() = 0;
  virtual void OnTraySelectStyle(InputStyle style) = 0;
  virtual void OnTrayToggleRestoreInvalid() = 0;
  virtual void OnTrayToggleLaunchAtLogin() = 0;
  virtual void OnTraySelectLanguage(AppLanguage language) = 0;
  virtual void OnTraySwitchToUs() = 0;
  virtual void OnTrayDownloadUpdate() = 0;
  virtual void OnTraySkipUpdate() = 0;
  virtual void OnTrayOpenShowcase() = 0;
  virtual void OnTrayOpenSettings() = 0;
  virtual void OnTrayQuit() = 0;
};

// Manages the Windows notification area (system tray) icon, dynamic vector
// glyph, tooltip, and native context menu matching the macOS menu bar.
class TrayIcon {
 public:
  static constexpr UINT kTrayIconId = 1;

  TrayIcon(HWND owner_hwnd, UINT callback_msg, TrayDelegate& delegate);
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  bool Create(const TrayState& initial_state);
  void Update(const TrayState& state);
  void RecreateAfterExplorerRestart();
  void Destroy();

  // Handles `callback_msg` notifications from Shell_NotifyIconW.
  void HandleTrayMessage(WPARAM wparam, LPARAM lparam);

 private:
  void ShowContextMenu();
  void ApplyIconAndTooltip();
  static std::wstring BuildTooltip(const TrayState& state);
  static TrayIconKind ResolveIconKind(const TrayState& state);

  TrayDelegate& delegate_;
  TrayState state_;
  HWND owner_hwnd_ = nullptr;
  HICON current_icon_ = nullptr;
  UINT callback_msg_ = 0;
  bool installed_ = false;
};

}  // namespace okeytre::win

#endif  // OKEYTRE_WINDOWS_TRAY_ICON_H_
