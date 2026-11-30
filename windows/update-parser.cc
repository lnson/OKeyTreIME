// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

#include "windows/update-parser.h"

#include <windows.h>
#include <winhttp.h>

#include "absl/cleanup/cleanup.h"
#include "absl/strings/ascii.h"
#include "absl/strings/match.h"
#include "windows/localization.h"
#include "yyjson.h"

namespace okeytre::win {

namespace {

constexpr std::string_view kWindowsTagPrefix = "windows-";
constexpr std::string_view kMacOSTagPrefix = "macos-";

bool IsWindowsAssetName(std::string_view name) {
  const bool is_archive = absl::EndsWithIgnoreCase(name, ".zip") ||
                          absl::EndsWithIgnoreCase(name, ".exe") ||
                          absl::EndsWithIgnoreCase(name, ".msi");
  const bool mentions_win = absl::StrContainsIgnoreCase(name, "windows") ||
                            absl::StrContainsIgnoreCase(name, "win64") ||
                            absl::StrContainsIgnoreCase(name, "x64");
  return is_archive && mentions_win;
}

std::string_view GetJsonString(yyjson_val* obj, const char* key) {
  yyjson_val* val = yyjson_obj_get(obj, key);
  if (!yyjson_is_str(val)) return {};
  return {yyjson_get_str(val), yyjson_get_len(val)};
}

std::optional<AppVersion> ParseWindowsReleaseTag(
    std::string_view raw_tag, bool& is_explicit_windows_tag) {
  const std::string_view trimmed = absl::StripAsciiWhitespace(raw_tag);
  if (absl::StartsWithIgnoreCase(trimmed, kMacOSTagPrefix)) {
    return std::nullopt;
  }
  if (absl::StartsWithIgnoreCase(trimmed, kWindowsTagPrefix)) {
    const std::string_view suffix = trimmed.substr(kWindowsTagPrefix.size());
    if (suffix.empty()) return std::nullopt;
    is_explicit_windows_tag = true;
    return AppVersion::Parse(suffix);
  }
  is_explicit_windows_tag = false;
  return AppVersion::Parse(trimmed);
}

std::optional<UpdateRelease> ParseCandidateWindowsRelease(
    yyjson_val* release_obj, const AppVersion& current_version) {
  if (!yyjson_is_obj(release_obj)) return std::nullopt;

  if (yyjson_is_true(yyjson_obj_get(release_obj, "draft")) ||
      yyjson_is_true(yyjson_obj_get(release_obj, "prerelease"))) {
    return std::nullopt;
  }

  const std::string_view tag_name = GetJsonString(release_obj, "tag_name");
  if (tag_name.empty()) return std::nullopt;

  bool is_explicit_windows_tag = false;
  const std::optional<AppVersion> candidate_version =
      ParseWindowsReleaseTag(tag_name, is_explicit_windows_tag);
  if (!candidate_version.has_value() || *candidate_version <= current_version) {
    return std::nullopt;
  }

  bool has_any_asset = false;
  bool has_windows_asset_name = false;
  std::optional<std::string> win_download_url;
  yyjson_val* assets = yyjson_obj_get(release_obj, "assets");
  if (yyjson_is_arr(assets)) {
    has_any_asset = yyjson_arr_size(assets) > 0;
    size_t idx = 0;
    size_t max = 0;
    yyjson_val* item = nullptr;
    yyjson_arr_foreach(assets, idx, max, item) {
      if (!yyjson_is_obj(item)) continue;
      const std::string_view name = GetJsonString(item, "name");
      if (!IsWindowsAssetName(name)) continue;
      has_windows_asset_name = true;
      const std::string_view url = GetJsonString(item, "browser_download_url");
      if (!win_download_url.has_value() && IsValidatedGitHubUrl(url)) {
        win_download_url = std::string(url);
      }
    }
  }

  // Ignore unprefixed legacy tags whose non-empty asset list contains only
  // non-Windows installers (e.g. macOS .pkg / .dmg).
  if (!is_explicit_windows_tag && has_any_asset && !has_windows_asset_name) {
    return std::nullopt;
  }

  const std::string_view html_url = GetJsonString(release_obj, "html_url");
  if (!IsValidatedGitHubUrl(html_url)) {
    return std::nullopt;
  }
  return UpdateRelease{
      .tag_name = std::string(tag_name),
      .version = *candidate_version,
      .release_page_url = std::string(html_url),
      .windows_download_url = std::move(win_download_url),
  };
}

}  // namespace

bool IsValidatedGitHubUrl(std::string_view url) {
  const std::wstring wurl = Utf8ToWide(url);
  if (wurl.empty()) return false;

  URL_COMPONENTS uc{};
  uc.dwStructSize = sizeof(uc);
  uc.dwHostNameLength = static_cast<DWORD>(-1);
  if (!WinHttpCrackUrl(wurl.data(), static_cast<DWORD>(wurl.size()),
                       ICU_REJECT_USERPWD, &uc) ||
      uc.nScheme != INTERNET_SCHEME_HTTPS ||
      uc.nPort != INTERNET_DEFAULT_HTTPS_PORT || uc.lpszHostName == nullptr ||
      uc.dwHostNameLength == 0) {
    return false;
  }
  const std::string host =
      WideToUtf8(std::wstring_view(uc.lpszHostName, uc.dwHostNameLength));
  if (absl::StrContains(host, '\\')) return false;

  return absl::EqualsIgnoreCase(host, "github.com") ||
         absl::EndsWithIgnoreCase(host, ".github.com") ||
         absl::EndsWithIgnoreCase(host, ".githubusercontent.com");
}

std::optional<UpdateRelease> ParseLatestGitHubRelease(
    std::string_view json_body, const AppVersion& current_version) {
  yyjson_doc* doc = yyjson_read(json_body.data(), json_body.size(), 0);
  if (doc == nullptr) return std::nullopt;
  const auto free_doc = absl::MakeCleanup([doc]() { yyjson_doc_free(doc); });

  yyjson_val* root = yyjson_doc_get_root(doc);
  if (root == nullptr) return std::nullopt;

  if (yyjson_is_obj(root)) {
    return ParseCandidateWindowsRelease(root, current_version);
  }
  if (!yyjson_is_arr(root)) {
    return std::nullopt;
  }

  std::optional<UpdateRelease> best_release;
  size_t idx = 0;
  size_t max = 0;
  yyjson_val* item = nullptr;
  yyjson_arr_foreach(root, idx, max, item) {
    std::optional<UpdateRelease> candidate =
        ParseCandidateWindowsRelease(item, current_version);
    if (!candidate.has_value()) continue;
    if (!best_release.has_value() ||
        candidate->version > best_release->version) {
      best_release = std::move(candidate);
    }
  }
  return best_release;
}

}  // namespace okeytre::win
