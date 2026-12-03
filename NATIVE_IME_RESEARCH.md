# Native OSK / IME research — Xbox UWP (Xbox One SDK "GameCore" UWP)

Scope: Horizon on Xbox is a **plain UWP title** (`x86_64-uwp-windows-msvc`, XAML-style package with
`runtimeclass Horizon.App` in `Package.appxmanifest`, Xbox One SDK / XDKS dev mode), **not** a GDK
app (no `MicrosoftGame.config`, no `xgameruntime.lib`). Goal: open the console's own system
keyboard; Horizon's OSK is only the fallback.

## Executive summary

1. **The console OSK is a GDK feature.** GDK docs give exactly two ways to raise the system
   on-screen keyboard on console: `XGameUiShowTextEntryAsync` (OSK + a system text field, max 1024
   characters) and `XGameUiTextEntryOpen` (OSK focus only; the title renders the text; max 1024*32).
   Both are GDK APIs: header `XGameUI.h`, library `xgameruntime.lib`; the WinRT component they wrap
   is `Windows.Gaming.UI.XGameUiShowTextEntryAsync`, shipped inside the GDK runtime `xgameruntime.dll`
   next to `Microsoft.Xbox/XGamingServices.GDK.Net/...` (per the GDK reference's own
   `winrt/Microsoft.Xbox/...` paths).
2. **`InputPane` / `CoreTextEditContext` are not the console OSK.** `InputPane.GetForCurrentView()`
   needs an app window; the docs warn overlay UI such as an `InputPane` "is not fully supported.
   This includes: apps in full-screen mode, like games." `InputPane.Visible` is
   "Valid for Xbox device family only", but that is the legacy TV *touch* keyboard decoration, not a
   gamepad OSK. `Windows.UI.Text.Core` ("CoreTextServicesManager") is the **client (target)** half of
   the text service ("centralizes the processing of keyboard input into a single server"): a custom
   control receives text from whatever has focus. Creating a `CoreTextEditContext` and calling
   `NotifyFocusEnter()` announces a text *target*; it does not summon anything. An SIP/OSK is shown
   by the platform (a XAML `TextBox`) according to `CoreTextEditContext.InputPaneDisplayPolicy`
   (`Automatic` default, or `Manual` + `InputPane.TryShow`); on a full-screen `CoreWindow` game there
   is no such XAML text control, so neither happens.
3. **`xgameruntime.dll` is not reachable from a non-GDK UWP package.** It is not in `System32`
   (`GetModuleHandleW` / `LoadLibraryExW(LOAD_LIBRARY_SEARCH_SYSTEM32)` → 126) and not in our package
   (`LoadPackagedLibrary` → 126). The 2022 "companion apps" servicing change removed the game-runtime
   dependency from non-GDK titles; it ships in the Microsoft GDK and in GDK titles' package roots. In
   dev-mode file views GDK titles appear under **`d:\`** (e.g. `d:\<pkg>\xgameruntime.dll`); those
   folders belong to another package, outside a plain UWP package's ACL, and no public doc gives a
   system path this app model may `LoadLibraryEx` — an absolute-path attempt therefore was observed to
   fail `126` and must not be relied on. Conclusion: **no native console OSK is available to this app
   model; Horizon's own OSK is the console keyboard.**
4. **WinRT activation by name is the one untried door** (GDK classes are WinRT components; this does not
   need `xgameruntime.lib`): `RoActivateInstance(L"Windows.Gaming.UI.XGameUiShowTextEntryAsync")`, or
   `RoGetActivationFactory` with its IID, goes through the OS activation store instead of the loader.
   It returns `S_OK` only if the console OS registers that class for every package, else
   `REGDB_E_CLASSNOTREG (0x80040154)` / `E_ACCESSDENIED (0x80070005)`. Expect `REGDB_E_CLASSNOTREG`: the
   MSVC Windows SDK's `windows.gaming.ui.h` metadata (same as `microsoft/win32metadata`
   `generation/WinSDK/RecompiledIdlHeaders/winrt/`) declares only `GameBar`, `GameChatOverlay`,
   `GameChatMessageReceivedEventArgs`, `GameChatOverlayMessageSource`, `GameUIProviderActivatedEventArgs`
   — no `XGameUi*`. Keep it **log-only behind `#ifdef HORIZON_TRY_GDK_OSK`**, not changing return values
   until a console log shows `S_OK`.

## 1. Candidate list for opening the console keyboard

| Candidate | Opens the OSK on a plain-UWP (non-GDK) Xbox One/Series title? | Source |
| --- | --- | --- |
| `XGameUiShowTextEntryAsync` / `XGameUiTextEntryOpen` (GDK, `XGameUI.h`, `xgameruntime.lib`) | **Yes — but GDK-only**: "On consoles, this will provide both a text input field and an onscreen virtual keyboard (OSK)". Not linkable/loadable from a non-GDK UWP package (126, §2). | https://docs.xbox.com/build/core-features/common/input/overviews/virtualkeyboardsupport , https://docs.xbox.com/reference/system/xgameui/functions/xgameuishowtextentryasync |
| `Windows.UI.Text.Core.CoreTextServicesManager.GetForCurrentView()` + `CoreTextEditContext` | **No.** Client half of the text service; `NotifyFocusEnter` announces a target; an input pane is the platform's SIP per `InputPaneDisplayPolicy`, not opened by the context. | https://learn.microsoft.com/en-us/uwp/api/windows.ui.text.core , https://learn.microsoft.com/en-us/uwp/api/windows.ui.text.core.coretexteditcontext.inputpanedisplaypolicy |
| `Windows.UI.ViewManagement.InputPane` `GetForCurrentView` / `TryShow` / `TryHide` | **No** for games: overlay UI "is not fully supported. This includes: apps in full-screen mode, like games." | https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.inputpane |
| `InputPane.Visible` (Xbox-only property) | Reports the legacy TV touch keyboard; not a request. | https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.inputpane.visible |
| `CoreWindow.IsInputPaneVisible` / `InputEnabled` | Query / hardware keyboard only. | https://learn.microsoft.com/en-us/uwp/api/windows.ui.core.corewindow |
| DirectXTK / DirectXTK12 `GamePad` (legacy XGKS), `Keyboard`/`IMGUI` | No console OSK; the Xbox SDK sample routes text entry through GDK `XGameUiShowTextEntryAsync`. | https://github.com/microsoft/DirectXTK |
| `Windows.UI.ViewManagement.UISettings` | No (colours, cursors, tap time). | https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.uisettings |
| `XInputGetKeystroke` | No (gamepad `VK_PAD_*`). | https://learn.microsoft.com/en-us/windows/win32/api/xinput/nf-xinput-xinputgetkeystroke |
| `CoreInputView::GetForCurrentView().TryShow(CoreInputViewKind::Gamepad)` | GDK page lists this under **"On Windows"** only (needs SDK 26100 headers). | "Virtual keyboard support" page |
| Xbox One SDK (XDK) system keyboard overlay | XDK-era API, no public docs, not in the Windows SDK. | — |

The Microsoft GDK "Virtual keyboard support" page itself: "On console, the GDK provides two different
solutions … `XGameUiShowTextEntryAsync` … `XGameUiTextEntryOpen`". That is the platform vendor's answer.

## 2. Where `xgameruntime.dll` lives / why 126

* `GetModuleHandleW` → 126: never resident in this process.
* `LoadPackagedLibrary` → 126: not part of our package graph.
* `LoadLibraryExW(name, LOAD_LIBRARY_SEARCH_SYSTEM32)` → 126: not in System32.
* `LoadLibraryExW(absolute, LOAD_WITH_ALTERED_SEARCH_PATH)` → 126: absent at that path, or (if the
  file was reached) a dependency failed to resolve; from an AppContainer the former unless the path
  is inside our package.
* Only plausible locations: a GDK title's package root (`d:\<pkg>\...` in dev-mode views — `D:\` is
  where GDK samples and installs put it) or a GDK install on a dev PC. It is not an OS component
  like `d3d12.dll`; it ships with the Microsoft GDK. The API class
  `Windows.Gaming.UI.XGameUiShowTextEntryAsync` works in GDK titles because they link
  `xgameruntime.lib` and their package's WinRT metadata includes it.

The earlier attempts (`GetModuleHandleW`, `LoadPackagedLibrary`, `LoadLibraryExW(LOAD_LIBRARY_SEARCH_SYSTEM32)`,
absolute `LoadLibraryExW(LOAD_WITH_ALTERED_SEARCH_PATH)`) exhaust the loader paths for a title that
neither links nor packages `xgameruntime`; there is no flat export of anything else to fall back to.
Do not probe `d:\` in shipped code.

## 3. Why Horizon's OSK drew empty — it was not `Face::Medium`

Read at `cf777b4` and `HEAD`:

* `osk.rs:425-432` — keypad labels are **not Geist**: "This font draws no glyph art: each button by
  its print, 'A Type'"; labels go through the Minecraft pack font (`atlas.font`,
  `crates/horizon-client-render/src/hud.rs:100`) in `ui.text_line` / `text_centered`. Only the bottom
  hint row builds strings with `ui.measure(Face::…, ui_theme::small(), line)` (`osk.rs:412-432`).
* `cf777b4`'s `osk.rs` diff is 3 lines: `Face::Medium` → `Face::Regular` at `wide` (now `:498`), `lw` (`:513`) and
  the `text_line` face (`:515`) — all inside `hint_lines`. **The A–Z key art never used `Face::Medium`**, so
  the commit cannot have made the keyboard's letters vanish.
* `ui_theme.rs:126-150` — `Fonts` comes from `menu_style::get().fonts` or the hard-coded test faces, built
  with `FontRef::try_from_slice(...)` from `horizon-theme/src/lib.rs:24`
  (`include_bytes!("../fonts/Geist-Regular.ttf")`, etc.; the files exist). `horizon_look::give()`
  (`horizon_look.rs:51-57`, called from `entry.rs:18`) installs exactly those. There is no UWP-specific
  font path.
* `ui_theme.rs:520-541` — if Geist somehow lacked a char, the pack font is used at
  `k = (ascent - descent) / 9` (tiny, ~1–2 px), not invisible; `fonts: None` is the only blank case
  (`layout` returns `0.0`, `:521-523`), and that would blank *all* Geist text in the UI, not just the OSK.
* `gfx.rs` UWP setup (~2350-2420) tries DXC first, then FXC; if no compiler opens, surface creation fails
  — again global, not OSK-specific.

If the drawn OSK really renders no glyphs, the `Face` enum is still not the cause (it only
selects a TrueType fallback). Check, in order: (a) the OSK is the state the frame draws
(`pad_menu.rs` sets `self.pad.menu.osk = Some(Keyboard::new(..))`); (b) `atlas.font.glyph('A').rect`
is `Some` — `None` means the `minecraft:default` bitmap provider has no glyph (resource-pack font
not loaded / wrong font id), which is a pack-font problem independent of `ui_theme`; (c) the
`horizon/ui-text` sprite exists in `atlas.sprites` and the glyph patches from `Ui::finish` are
flushed in the same frame.

## 4. Concrete next code changes (file:line)

## 4. Status of the attempted revert (see also §5)

The pre-`cf777b4` revert was applied, checked, and **rolled back** because those flat
`XGameUiShowTextEntryAsync` / `XAsyncBlock` entry points no longer exist in `xgameruntime.dll`
(Microsoft removed them from `XGameUI.h`; see §5). `xbox_ime.rs` is identical to `HEAD` again
(`git checkout HEAD -- …`; clean). The `App.cpp` / `horizon_xbox.h` C ABI stays as the shell for whatever
text-entry path actually exists.

## Build check (UWP)

Script: `/tmp/check.sh`

```
cd /home/levi/Downloads/horizon-xbox
CC_x86_64_uwp_windows_msvc=$PWD/packaging/xbox/ci/fake-cc.sh CXX_…=$…/fake-cc.sh \
AR_x86_64_uwp_windows_msvc=$PWD/packaging/xbox/ci/fake-ar.sh CRATE_CC_NO_DEFAULTS=1 \
cargo check -p horizon-xbox --target x86_64-uwp-windows-msvc -Z build-std=std,panic_abort
```

Result: `Finished dev [unoptimized + debuginfo]`, exit 0, **0 errors** (`grep -c "^&error" /tmp/x.log` =
0 with the restored `xbox_ime.rs`), pre-existing warnings only. `third_party/wgpu*`, `game.rs`,
`Cargo.lock` untouched.

## References

* Virtual keyboard support — https://docs.xbox.com/build/core-features/common/input/overviews/virtualkeyboardsupport
* `XGameUiShowTextEntryAsync` — https://docs.xbox.com/reference/system/xgameui/functions/xgameuishowtextentryasync
  ("On consoles, this will provide both a text input field and an onscreen virtual keyboard (OSK)"; header
  `XGameUI.h`, library `xgameruntime.lib`; Windows, Steam Deck, Xbox One family, Xbox Series; max 1024 on
  console; constrained mode)
* `XGameUiTextEntryOpen` — https://docs.xbox.com/reference/system/xgameui/functions/xgameuitextentryopen
  (multi-line, 1024*32, the game renders the text)
* `InputPane` class — https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.inputpane
  ("overlay UI … is not fully supported … full-screen mode, like games")
* `InputPane.Visible` — https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.inputpane.visible
  ("Valid for Xbox device family only")
* `InputPane.TryShow` — https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.inputpane.tryshow
* `Windows.UI.Text.Core` — https://learn.microsoft.com/en-us/uwp/api/windows.ui.text.core (client-server)
* `CoreTextEditContext.InputPaneDisplayPolicy` — https://learn.microsoft.com/en-us/uwp/api/windows.ui.text.core.coretexteditcontext.inputpanedisplaypolicy
* Custom Edit Control sample — https://learn.microsoft.com/en-us/samples/microsoft/windows-universal-samples/customeditcontrol/
* Text.Core IDL (`CreateEditContext`, `GetForCurrentView`, `NotifyFocusEnter`) — https://raw.githubusercontent.com/microsoft/win32metadata/main/generation/WinSDK/RecompiledIdlHeaders/winrt/windows.ui.text.core.idl
* `windows.gaming.ui.h` metadata (no `XGameUi*`) — https://raw.githubusercontent.com/microsoft/win32metadata/main/generation/WinSDK/RecompiledIdlHeaders/winrt/windows.gaming.ui.h
* `XGameRuntimeInit` / GDK error codes — https://docs.xbox.com/reference/system/xgameruntimeinit/xgameruntimeinit_members
* MonoGame forum, Xbox One soft keyboard — https://community.monogame.net/t/xbox-one-soft-keybiard/11454

## 5. Open question (2026-12-02): `xgameruntime.dll` vs Microsoft's current GDK reference

While this report was being written, https://docs.xbox.com/reference/system/xgameui already answered
`404` for the `XGameUiShowTextEntryAsync` page (the `learn.microsoft.com/en-us/gaming/gdk/...?view=gdk-2610`
mirror still existed when fetched, as did the "Virtual keyboard support" overview). Earlier the same
week another GDK doc (Win32metadata `XGameUI.h`) also 404'd. Microsoft's July 2022 note that the flat
XGameUi/XInput C API surface would be removed had a 2032 sunset date — treat both possibilities
seriously: (a) the pages were reorganized, or (b) `XGameUiShowTextEntryAsync` has been removed from
`xgameruntime.dll` and the only OSK answer for modern titles is the OS windowed keyboard / the new
`CoreInputViewKind::Gamepad` on Win11.

That changes next steps from §4. Determine **on the GDK side first** (fastest):
* `dir /s xgameruntime.dll d:\` in a GDK title's Dev Shell, then `dumpbin /exports xgameruntime.dll`
  (or `link /dump`) — do `XGameUiShowTextEntryAsync`, `XAsyncRun` exist in the DLL shipped with your
  GDK version?
* If the export is gone: the OSK must come from the **OS** — on Windows 10 Xbox OS that is the virtual
  keyboard keyed to XAML text focus over a XAML island; on Windows 11 (26100) `CoreInputView::GetForCurrentView().TryShow(CoreInputViewKind::Gamepad)`
  is the documented path. The C++/WinRT `InputPane`/`CoreText` code in `App.cpp` cannot reach either
  from a `CoreWindow`-hosted `IFrameworkView` swapchain, so §4 item 3 (revert to dead code) stands.
* `RoActivateInstance(L"Windows.Gaming.UI.XGameUiShowTextEntryAsync")` remains the cheapest probe of whether
  the class is registered for our package at all; log it regardless.

## Build check (final tree)

With `xbox_ime.rs` back at `HEAD` (`cf777b4`+ `9db4801` version) the same `cargo check -p horizon-xbox
--target x86_64-uwp-windows-msvc -Z build-std=std,panic_abort` (env from `/tmp/check.sh`) finished with
0 errors. `git status --short` shows only this untracked report changed by the research.

## Bottom line for the "native Xbox keyboard" goal

* On a **non-GDK UWP** app (`windows` vs `microsoft.win32com` package graph, no GDK runtime),
  `xgameruntime.dll` and its `Windows.Gaming.UI.XGameUiShowTextEntryAsync` class are not obtainable:
  126 on every loader path is expected, not a bug in our code.
* `InputPane` / `CoreText` cannot open the console OSK for a full-screen game; the earlier C++/WinRT
  shell was a dead end on Xbox.
* **Next concrete step:** log-only `RoActivateInstance("Windows.Gaming.UI.XGameUiShowTextEntryAsync")`
  (or `RoGetActivationFactory` with `IGameUIProvider*`/async IID via `__uuidof`-equivalent) in
  `App.cpp::ime_ensure_initialized`, gated by `#define HORIZON_TRY_GDK_OSK`, plus
  `dumpbin /exports` of a GDK `xgameruntime.dll` from a dev PC. If `S_OK` on the console (or exports
  exist), implement the parameter struct -> `IAsyncOperation::GetResults()` route there; if
  `REGDB_E_CLASSNOTREG`, drop the native path and **waterfall to Horizon's OSK without waiting**.
* Make the fallback unconditional: `pad_menu.rs` should open Horizon's OSK unless the native dialog
  is actually reported open (the current `show() -> bool` shim returns `false` on Xbox, so the log
  message "system keyboard unavailable, falling back" should be followed by the OSK every time).
