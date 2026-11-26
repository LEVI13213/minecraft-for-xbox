# Horizon on Xbox Series S

Unofficial UWP port: the Rust game (`crates/horizon-xbox`, a staticlib) linked into a small
C++/WinRT CoreWindow shell (`packaging/xbox`). It runs in Xbox **Developer Mode** (sideloaded),
not from the Store. DirectX 12 is used for rendering.

> Status: written without access to a Windows SDK or a console. The Rust and C++ code has
> **not been compiled or run yet**; the first GitHub run will likely need small fixes.

Mojang's files are **never** part of this repository or of the build. You add your own.

## 1. Extract your own assets (Linux / Fedora)

Needs only `python3`. Have your own Minecraft Java Edition installed and played once from the
official launcher (that is where the sounds come from).

```sh
python3 tools/xbox_asset_tool.py
```

A page opens at <http://127.0.0.1:8765> (reachable from this machine only). Drag your client jar
(`~/.minecraft/versions/<version>/<version>.jar`) onto it. Textures, models, languages, fonts
and the sounds are extracted into `xbox-assets/resources/assets/`, which `.gitignore` excludes.

Flatpak, Prism or another folder: enter its path in the page, or `--minecraft-dir DIR`.

### The rest of the resources

The game also needs `horizon-resources.json`, block registry, tags and so on. They are generated
from Mojang's own code, which needs Java, with the project's preparer:

```sh
cargo run -p horizon-prepare -- --prepare --complete
# result: .local/horizon-client/<version>/
```

Copy that folder's content (it has the `horizon-resources.json`) over `xbox-assets/resources/`.
The asset tool's output is the same `assets/` layout, so the two merge cleanly.

## 2. Build with GitHub Actions

1. Push the repository to GitHub.
2. **Actions → build → Run workflow** (it also runs on every push and pull request).
3. When it is green, download the artifact **horizon-xbox-msix**: it holds
   `Horizon-Xbox-<version>-x64.msix` and `horizon-dev.cer`.

The workflow (`.github/workflows/build.yml`, `windows-latest`) installs Rust nightly with
`rust-src` and the `x86_64-uwp-windows-msvc` target, adds the Visual Studio UWP build tools,
builds the staticlib with `-Z build-std`, builds the shell with MSBuild, and signs the package
with a throwaway self-signed certificate.

## 3. Install on the console

1. Console: enable **Developer Mode** (Dev Home) and set **Game** as the resource mode, so the
   manifest's `expandedResources` really gives the game the full RAM (~8 GB for the game;
   the Series S has 10 GB, the system keeps the rest).
2. Open the console's **Device Portal** (`https://<console-ip>:11443`) → **My games & apps → Add**.
3. Upload `horizon-dev.cer` first (Device Portal → Certificates / the install page), then the `.msix`.
4. Put the resources on the console: Device Portal → **File Explorer → LocalAppData →
   Horizon.XboxSeriesS → LocalState → `resources`**, and upload your `xbox-assets/resources` plus
   the prepared files there. (Or a USB drive with `horizon/resources/`.)
5. Start Horizon from **My games & apps**. The pad is read through `Windows.Gaming.Input`,
   with rumble in the motors and the impulse triggers. Logs are in `LocalState/logs`.

## Files

| Path | What |
|---|---|
| `crates/horizon-xbox` | the staticlib; C ABI `horizon_xbox_*` in `crates/horizon-client/src/xbox_main.rs` |
| `crates/horizon-client/src/game/xbox_input.rs` | pad state and rumble, read by `game/pad.rs` |
| `third_party/winit/src/platform_impl/uwp` | winit backend for the CoreWindow |
| `packaging/xbox/src` | C++/WinRT shell (`App.cpp`) and the C header (`horizon_xbox.h`) |
| `packaging/xbox/Package.appxmanifest` | Xbox-only manifest, `expandedResources` |
| `tools/xbox_asset_tool.py` | the local drag-and-drop asset tool |
