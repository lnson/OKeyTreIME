# ÔKêyTre

**[Tiếng Việt](#tiếng-việt) · [English](#english)**

---

## Tiếng Việt

**ÔKêyTre** ra đời nhằm cải thiện trải nghiệm gõ tiếng Việt trên **macOS**, **Windows** và **ChromeOS (Chromebook)**. Các tính năng chính bao gồm:

### 1. Kiểu gõ & Gõ xen kẽ tiếng Anh
- **Hỗ trợ nhiều kiểu gõ**, gồm có **Telex**, **VNI** và **VIQR**.
- **Bỏ dấu tự do**: Cho phép gõ dấu thanh và dấu mũ/móc ở bất kỳ vị trí nào trong âm tiết.
- **Tự động khôi phục từ không phải tiếng Việt**: Ngay khi chuyển sang từ mới, các từ chứa tổ hợp âm không thể có trong tiếng Việt (như `window`, `user`, `text`, `source`, `lexi`) sẽ tự động được trả về chuỗi phím gốc mà không cần chuyển bàn phím. Có thể bật/tắt nhanh ngay trên thanh menu / khay hệ thống hoặc trong **Cài đặt → Bỏ dấu & Chính tả**.
- **Khôi phục thủ công bằng hai phím Shift**: Nhấn đồng thời **⇧ Trái + ⇧ Phải** (ngay trong lúc gõ hoặc ngay cả khi đã nhấn dấu cách/dấu câu kết thúc từ, ví dụ `roof ` → `rồ `) để trả từ vừa gõ về ký tự gốc.
- **Bật/tắt nhanh bộ gõ**: Chuyển nguồn nhập bằng **Control + Space** (hoặc **🌐**) trên macOS / ChromeOS, hoặc chọn **Tắt** trên khay hệ thống / nhấn đồng thời **Ctrl Trái + Ctrl Phải** trên Windows.
- **Tối ưu hoá việc sửa từ tại con trỏ**: Quay lại sửa chữ trên cùng một dòng dễ dàng và đặt con trỏ trực tiếp vào từ để sửa dấu trong các ứng dụng chuẩn (`InputMethodKit` trên macOS / Windows UI Automation). Trên macOS, có thể bật tuỳ chọn **Tích hợp sâu** để hỗ trợ đầy đủ phím mũi tên và chỉnh sửa dòng lệnh trong Terminal.

### 2. Bỏ dấu & Chính tả
Có thể bật/tắt riêng từng quy tắc trong mục **Bỏ dấu & Chính tả**:
- **Đặt dấu theo chính tả kiểu mới**: `hoà`, `khoẻ`, `thuý` thay vì `hòa`, `khỏe`, `thúy`.
- **Tự động khôi phục từ không phải tiếng Việt**: Mặc định bật, giúp gõ tiếng Anh xen kẽ tự nhiên.
- **Tự động sửa chính tả & nguyên âm đôi**:
  - `"ưo"` thành `"ươ"`
  - `"ng + i/e"` thành `"nghi/nghe"`
  - `"ngh + a/o/u"` thành `"nga/ngo/ngu"`

### 3. Tích hợp hệ thống
- **macOS**: Tích hợp nguyên bản dưới dạng bộ gõ hệ thống (`InputMethodKit` — biểu tượng **`ÔKT`** trên thanh menu nguồn đầu vào, cài đặt qua trình cài đặt `.pkg` vào `/Library/Input Methods/OKeyTre.app`), hoạt động ngay mà không cần cấp quyền Trợ năng (Accessibility). Hỗ trợ tuỳ chọn **Tích hợp sâu** (cấp quyền Trợ năng khi người dùng chủ động bật) để gõ không gạch chân toàn hệ thống và hỗ trợ trọn vẹn phím mũi tên / chỉnh sửa dòng lệnh trong ứng dụng Terminal.
- **Windows**: Ứng dụng Win32 C++23 thuần (không phụ thuộc .NET runtime), chạy gọn trên khay hệ thống với giao diện Fluent hỗ trợ chế độ Sáng/Tối, tự động phát hiện bố cục bàn phím hệ thống, đọc văn bản quanh con trỏ qua UI Automation và tự kiểm tra cập nhật.
- **ChromeOS (Chromebook)**: Tiện ích mở rộng bộ gõ hệ thống Manifest V3 (`chrome.input.ime`) chạy trực tiếp nhân C++23 biên dịch sang WebAssembly (`.wasm`), hỗ trợ menu chuyển kiểu gõ trên thanh kệ ChromeOS, đọc văn bản quanh con trỏ qua `onSurroundingTextChanged` và trang Cài đặt song ngữ Sáng/Tối.

### 4. Cài đặt
- **macOS (Homebrew)**:
  ```zsh
  brew install --cask lnson/tap/okeytre
  ```
- **Windows (Microsoft Store)**: Cài đặt từ [Microsoft Store](https://apps.microsoft.com/detail/9P1C5D4W7TJG).
- **Windows (Winget)**:
  ```powershell
  winget install lnson.OKeyTre
  ```
- **ChromeOS (Chrome Web Store)**: Cài đặt từ [Chrome Web Store](https://chromewebstore.google.com/detail/%C3%B4k%C3%AAytre-vietnamese-ime/hjibfdblmdhlajdbbkppfpmmakonligp).
- Hoặc tải bộ cài trực tiếp từ [GitHub Releases](https://github.com/lnson/OKeyTreIME/releases).

### 5. Giấy phép
Bản quyền (C) 2026 `lnson`. Phân phối theo giấy phép [GNU General Public License v3.0](LICENSE).

---

## English

**ÔKêyTre** is an Input Method Engine (IME) designed to make Vietnamese typing on **macOS**, **Windows**, and **ChromeOS (Chromebook)** fast, accurate, and effortless. Key features include:

### 1. Input Methods & Seamless English Typing
- **Multiple input styles**, including **Telex**, **VNI**, and **VIQR**.
- **Free-order diacritics**: Type tone marks and vowel modifiers at any position within a syllable.
- **Auto-restore non-Vietnamese words**: As soon as you move on to the next word, words containing combinations impossible in Vietnamese (such as `window`, `user`, `text`, `source`, `lexi`) are automatically restored to their raw typed characters without switching keyboards. Toggleable directly from the menu bar / system tray or **Settings → Tones & Spelling**.
- **Ad-hoc restore via dual Shift**: Press **Left ⇧ + Right ⇧** simultaneously—either mid-word or even right after ending a word with Space/punctuation (e.g., `roof ` → `rồ `)—to restore the raw typed word on demand.
- **Quickly switch or toggle Vietnamese input**: Switch system input sources with **Control + Space** (or **🌐**) on macOS / ChromeOS, or choose **Off** from the system tray / press **Left Ctrl + Right Ctrl** simultaneously on Windows.
- **Streamlined cursor word editing**: Backspace into earlier words on the same line and click directly inside any word to edit its diacritics (`InputMethodKit` on macOS / Windows UI Automation). On macOS, optional **Deep Integration** adds full arrow-key and command-line editing support in Terminal.

### 2. Tones & Spelling
Each rule can be toggled individually under **Tones & Spelling**:
- **Modern Vietnamese orthography**: `hoà`, `khoẻ`, `thuý` instead of `hòa`, `khỏe`, `thúy`.
- **Auto-restore non-Vietnamese words**: Enabled by default for seamless bilingual Vietnamese/English typing.
- **Spelling & diphthong auto-correction**:
  - `"ưo"` to `"ươ"`
  - `"ng + i/e"` to `"nghi/nghe"`
  - `"ngh + a/o/u"` to `"nga/ngo/ngu"`

### 3. System Integration
- **macOS**: Native `InputMethodKit` (`IMKServer`) input source (**`ÔKT`** in the macOS Input Menu, installed via `.pkg` into `/Library/Input Methods/OKeyTre.app`) that works out of the box without Accessibility permissions, plus opt-in **Deep Integration** for underline-free typing across macOS and full arrow-key / command-line editing in Terminal.
- **Windows**: Native pure C++23 Win32 desktop application (zero .NET runtime dependency) with a system tray icon, Fluent Light/Dark Settings & Feature Showcase windows, Windows UI Automation caret reader, keyboard layout detection, and background update checks.
- **ChromeOS (Chromebook)**: System-level Manifest V3 input method extension (`chrome.input.ime`) running the portable C++23 engine compiled to standalone WebAssembly (`.wasm`), with ChromeOS shelf IME menu integration, `onSurroundingTextChanged` cursor word seeding, and a bilingual Light/Dark Options UI.

### 4. Installation
- **macOS (Homebrew)**:
  ```zsh
  brew install --cask lnson/tap/okeytre
  ```
- **Windows (Microsoft Store)**: Install from [Microsoft Store](https://apps.microsoft.com/detail/9P1C5D4W7TJG).
- **Windows (Winget)**:
  ```powershell
  winget install lnson.OKeyTre
  ```
- **ChromeOS (Chrome Web Store)**: Install from [Chrome Web Store](https://chromewebstore.google.com/detail/%C3%B4k%C3%AAytre-vietnamese-ime/hjibfdblmdhlajdbbkppfpmmakonligp).
- Or download directly from [GitHub Releases](https://github.com/lnson/OKeyTreIME/releases).

### 5. Building from Source
- **macOS**:
  ```zsh
  bazel test //...
  bazel build --config=release //:OKeyTreApp
  ```
  Or to build and publish the macOS `.pkg` installer (`build/OKeyTre-v*.pkg`, GitHub tag `macos-v<version>`):
  ```zsh
  ./scripts/release-pkg.sh --adhoc
  ```
- **Windows** (requires Visual Studio 2022 C++ Build Tools + Windows 10/11 SDK, Bazel/Bazelisk, and `win_flex`/`win_bison` on `PATH`):
  ```powershell
  .\scripts\build-windows.ps1 -Release -Package
  ```
  Or to build, verify static CRT, package, and publish to GitHub Releases (`windows-v<version>`):
  ```powershell
  .\scripts\release-windows.ps1 -Publish
  ```
  Or directly via Bazel:
  ```powershell
  bazel test //OKeyTre/ime/core/... //imec/... //invc/... //l10nc/... //windows/...
  bazel build --config=release --features=static_link_msvcrt //:OKeyTreWindows
  ```
- **ChromeOS (Chromebook)**:
  ```zsh
  ./scripts/build-chromeos.sh
  ```
  Or to bump the version, validate, and publish to the Chrome Web Store & GitHub Releases (`chromeos-v<version>`):
  ```zsh
  ./scripts/release-chromeos.sh 0.1.0 --publish-all
  ```
  Or directly via Bazel (`bazel-bin/chromeos/OKeyTre-ChromeOS.zip`):
  ```zsh
  bazel test -c opt //chromeos:ime-controller_test
  bazel build -c opt //:OKeyTreChromeOS
  ```

### 6. License
Copyright (C) 2026 `lnson`. Licensed under the [GNU General Public License v3.0](LICENSE).
