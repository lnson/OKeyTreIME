// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#ifndef OKEYTRE_WINDOWS_SETTINGS_WINDOW_H_
#define OKEYTRE_WINDOWS_SETTINGS_WINDOW_H_

#include <windows.h>

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "windows/localization.h"
#include "windows/settings-store.h"
#include "windows/ui-theme.h"
#include "windows/update-parser.h"

namespace okeytre::win {

enum class SettingsSection : uint8_t {
  kGeneral = 0,
  kCorrection = 1,
  kAdvanced = 2,
};

struct SettingsViewModel {
  std::optional<UpdateRelease> available_release;
  std::wstring current_version;

  int32_t max_buffer_size = 16;
  int32_t min_buffer_size = 10;
  int32_t max_allowed_buffer_size = 512;

  AppLanguage language = AppLanguage::kSystem;
  InputStyle style = InputStyle::kTelex;
  bool launch_at_login = false;
  bool auto_check_updates = true;
  bool is_checking_updates = false;
  bool did_confirm_up_to_date = false;
  bool modern_tone = true;
  bool restore_invalid_words = true;
  bool uo_horn = false;
  bool ng_to_ngh = false;
  bool ngh_to_ng = false;
};

class SettingsDelegate {
 public:
  virtual ~SettingsDelegate() = default;
  virtual void OnSettingsSelectLanguage(AppLanguage language) = 0;
  virtual void OnSettingsSelectStyle(InputStyle style) = 0;
  virtual void OnSettingsSetLaunchAtLogin(bool enabled) = 0;
  virtual void OnSettingsSetAutoCheckUpdates(bool enabled) = 0;
  virtual void OnSettingsCheckUpdatesNow() = 0;
  virtual void OnSettingsDownloadUpdate() = 0;
  virtual void OnSettingsOpenReleasesPage() = 0;
  virtual void OnSettingsSetModernTone(bool enabled) = 0;
  virtual void OnSettingsSetRestoreInvalid(bool enabled) = 0;
  virtual void OnSettingsSetUoHorn(bool enabled) = 0;
  virtual void OnSettingsSetNgToNgh(bool enabled) = 0;
  virtual void OnSettingsSetNghToNg(bool enabled) = 0;
  virtual void OnSettingsSetMaxBufferSize(int32_t size) = 0;
};

// Native Win32 + GDI+ Windows 11 Fluent Settings window mirroring macOS
// `ContentView` (sidebar navigation + General / Tones & Spelling / Advanced).
class SettingsWindow {
 public:
  explicit SettingsWindow(SettingsDelegate& delegate);
  ~SettingsWindow();

  SettingsWindow(const SettingsWindow&) = delete;
  SettingsWindow& operator=(const SettingsWindow&) = delete;

  void Show(const SettingsViewModel& model);
  void Update(const SettingsViewModel& model);
  void RefreshTheme();
  void Close();
  bool IsVisible() const;

 private:
  enum class HitTargetKind : uint8_t {
    kNone,
    kNavGeneral,
    kNavCorrection,
    kNavAdvanced,
    kDropdownLanguage,
    kDropdownStyle,
    kToggleLaunchAtLogin,
    kToggleAutoCheck,
    kButtonDownloadUpdate,
    kButtonCheckUpdates,
    kLinkManualDownload,
    kToggleModernTone,
    kToggleRestoreInvalid,
    kToggleUoHorn,
    kToggleNgToNgh,
    kToggleNghToNg,
  };

  struct HitRegion {
    HitTargetKind kind = HitTargetKind::kNone;
    Gdiplus::RectF rect;
  };

  static LRESULT CALLBACK WindowProc(HWND hwnd, UINT msg, WPARAM wparam,
                                     LPARAM lparam);
  LRESULT HandleMessage(UINT msg, WPARAM wparam, LPARAM lparam);

  void EnsureWindowClass();
  void CreateChildControls();
  void UpdateFontsAndBrushes();
  void SyncControlsFromModel();
  void LayoutChildControls();
  void Paint();
  void PaintSidebar(Gdiplus::Graphics& g, int width, int height);
  void PaintDetailPane(Gdiplus::Graphics& g, int width, int height);
  void PaintGeneralPane(Gdiplus::Graphics& g, float x, float y, float w);
  void PaintCorrectionPane(Gdiplus::Graphics& g, float x, float y, float w);
  void PaintAdvancedPane(Gdiplus::Graphics& g, float x, float y, float w);

  HitTargetKind HitTest(int x, int y) const;
  void HandleClick(HitTargetKind target);
  void ShowLanguageMenu();
  void ShowStyleMenu();

  SettingsDelegate& delegate_;
  SettingsViewModel model_;
  std::vector<HitRegion> hit_regions_;

  HWND hwnd_ = nullptr;
  HWND edit_buffer_size_ = nullptr;
  HWND updown_buffer_size_ = nullptr;

  HFONT ui_font_ = nullptr;
  HBRUSH brush_sidebar_ = nullptr;
  HBRUSH brush_card_ = nullptr;

  ThemePalette palette_;
  Gdiplus::RectF dropdown_language_rect_;
  Gdiplus::RectF dropdown_style_rect_;
  UINT dpi_ = 96;
  SettingsSection section_ = SettingsSection::kGeneral;
  HitTargetKind hovered_target_ = HitTargetKind::kNone;
  bool updating_controls_ = false;
  bool tracking_mouse_ = false;
};

}  // namespace okeytre::win

#endif  // OKEYTRE_WINDOWS_SETTINGS_WINDOW_H_
