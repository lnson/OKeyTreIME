// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#ifndef OKEYTRE_WINDOWS_UI_THEME_H_
#define OKEYTRE_WINDOWS_UI_THEME_H_

#include <windows.h>
#include <objidl.h>
#include <gdiplus.h>

#include <cstdint>
#include <string_view>

namespace okeytre::win {

struct ThemePalette {
  Gdiplus::Color window_bg;
  Gdiplus::Color sidebar_bg;
  Gdiplus::Color card_bg;
  Gdiplus::Color card_border;
  Gdiplus::Color divider;
  Gdiplus::Color hover_bg;
  Gdiplus::Color selected_bg;
  Gdiplus::Color control_bg;
  Gdiplus::Color control_border;

  Gdiplus::Color text_primary;
  Gdiplus::Color text_secondary;
  Gdiplus::Color text_on_accent;

  Gdiplus::Color accent_teal;
  Gdiplus::Color accent_teal_hover;
  Gdiplus::Color accent_teal_soft;
  Gdiplus::Color accent_blue;
  Gdiplus::Color accent_gray;
  Gdiplus::Color accent_orange;
  Gdiplus::Color accent_orange_soft;
  Gdiplus::Color accent_orange_border;
  Gdiplus::Color accent_green;
  Gdiplus::Color accent_green_soft;
  Gdiplus::Color accent_green_border;

  COLORREF win32_window_bg = RGB(243, 243, 243);
  COLORREF win32_sidebar_bg = RGB(236, 236, 236);
  COLORREF win32_card_bg = RGB(255, 255, 255);
  COLORREF win32_text_primary = RGB(27, 27, 27);
  COLORREF win32_text_secondary = RGB(95, 95, 95);

  bool dark = false;
};

enum class TrayIconKind : uint8_t {
  kVietnameseActive = 0,
  kOff = 1,
  kWarning = 2,
};

// Lazily initializes GDI+ on first UI window or vector-icon use and releases
// cached GDI+ resources before shutting GDI+ down at exit.
void EnsureGdiplusStarted();
void ShutdownGdiplusIfStarted();

// Queries Windows Personalize registry keys for Light/Dark mode.
bool IsAppDarkMode();
bool IsTaskbarDarkMode();

ThemePalette GetThemePalette(bool dark_mode);

// Applies Windows 11 dark titlebar and rounded corners when supported.
void ApplyWindowThemeAttributes(HWND hwnd, bool dark_mode);

// Applies light/dark UxTheme styling to native Win32 child controls.
void ApplyControlTheme(HWND hwnd, bool dark_mode);

// Configures Win32 native popup menus (`TrackPopupMenuEx`) to render in
// light or dark mode on Windows 10 1903+ and Windows 11.
void RefreshNativeMenuTheme(bool dark_mode);

int ScaleDpi(int value, UINT dpi) noexcept;
float ScaleDpiF(float value, UINT dpi) noexcept;

// Returns the preferred Windows UI font family ("Segoe UI Variable Text" on
// Windows 11, falling back to "Segoe UI" on earlier versions).
const wchar_t* PreferredUiFontFamily();

// Creates a Segoe UI Variable (or Segoe UI fallback) HFONT for native Win32
// child controls at the given DPI.
HFONT CreateUiFont(int point_size, int weight, UINT dpi);

// Loads the embedded high-resolution app icon PNG resource (cached).
Gdiplus::Bitmap* GetAppLogoBitmap();

enum class TextAlign : uint8_t {
  kLeft = 0,
  kCenter = 1,
  kRight = 2,
};

// GDI+ Fluent drawing primitives.
void DrawUiText(Gdiplus::Graphics& g, std::wstring_view text,
                const Gdiplus::Font& font, const Gdiplus::Color& color,
                const Gdiplus::RectF& rect, TextAlign align = TextAlign::kLeft,
                bool wrap = false);
void DrawCardBox(Gdiplus::Graphics& g, const Gdiplus::RectF& rect, float radius,
                 const ThemePalette& palette);
void DrawGlobeIcon(Gdiplus::Graphics& g, float x, float y, float size,
                   const Gdiplus::Color& color, UINT dpi);
void AddRoundedRectPath(Gdiplus::GraphicsPath& path,
                        const Gdiplus::RectF& rect, float radius);
void FillRoundedRect(Gdiplus::Graphics& g, const Gdiplus::RectF& rect,
                     float radius, const Gdiplus::Color& color);
void StrokeRoundedRect(Gdiplus::Graphics& g, const Gdiplus::RectF& rect,
                       float radius, const Gdiplus::Color& color,
                       float width = 1.0f);

void DrawToggleSwitch(Gdiplus::Graphics& g, const Gdiplus::RectF& rect,
                      bool is_on, bool is_hovered, const ThemePalette& palette);

void DrawFluentButton(Gdiplus::Graphics& g, const Gdiplus::RectF& rect,
                      std::wstring_view text, bool is_primary, bool is_hovered,
                      bool is_disabled, const ThemePalette& palette, UINT dpi);

void DrawFluentDropdown(Gdiplus::Graphics& g, const Gdiplus::RectF& rect,
                        std::wstring_view text, bool is_hovered,
                        const ThemePalette& palette, UINT dpi);

void DrawAppLogo(Gdiplus::Graphics& g, const Gdiplus::RectF& rect,
                 float corner_radius);

// Renders a crisp DPI-aware tray HICON (bamboo-green calligraphic "V" when
// active, red-framed slashed "V" when disabled, or amber Warning triangle).
// Caller owns the returned HICON.
HICON CreateTrayStatusIcon(TrayIconKind kind, bool dark_taskbar, UINT dpi);

}  // namespace okeytre::win

#endif  // OKEYTRE_WINDOWS_UI_THEME_H_
