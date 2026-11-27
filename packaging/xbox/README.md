# Horizon on Xbox Series S

Unofficial UWP port: the Rust game (`crates/horizon-xbox`, a staticlib) linked into a small
C++/WinRT CoreWindow shell (`packaging/xbox`). It runs in Xbox **Developer Mode** (sideloaded),
not from the Store. DirectX 12 is used for rendering.

> Status: the GitHub build compiles, links and packs the `.msix`. It has not been run on a console yet.

Mojang's files are **never** part of this repository or of the build. You add your own.

## 1. Prepare your resources (Linux / Fedora): one command

Have Minecraft (the version in `research-lock.json`) installed and started once in Prism Launcher,
its Flatpak, or the official launcher. Then:

```sh
python3 tools/xbox_asset_tool.py --auto --upload
```

That is all. The tool

1. looks in the usual places (`~/.var/app/org.prismlauncher.PrismLauncher/data/PrismLauncher`,
   `~/.local/share/PrismLauncher`, `~/.minecraft`, the Flatpak launcher, MultiMC) and picks the
   `client.jar` and the sound store of the pinned version itself,
2. builds `horizon-prepare` if needed and fetches a JDK into `~/.local/jdk` if the machine has none,
3. creates **everything** the game needs: `horizon-resources.json`, block data, registries, textures,
   sounds (about 700 MB, 28,000 files) in `xbox-assets/resources/` (gitignored),
4. with `--upload`: zips them and attaches them to a release `xbox-resources` of **your private**
   GitHub repository. Public repositories are refused, and the build refuses to embed them there.

Without `--upload` there is no upload; `python3 tools/xbox_asset_tool.py` (no flag) opens a page at
<http://127.0.0.1:8765> with your install preselected and a **Start** button instead.

## 2. Build with GitHub Actions

Push, or **Actions -> build -> Run workflow**. The workflow downloads `xbox-resources` from your
private repo, builds the Rust staticlib and the C++/WinRT shell, and packs **one** `.msix` that
contains the game *and* its data as app content. Download the artifact **horizon-xbox-msix**:
`Horizon-Xbox-<version>-x64.msix` (about 450 MB with the data) and `horizon-dev.cer`.

Without the release (or in a public repository) the `.msix` is built without game data; the build
log says so.

## 3. Install on the console

1. Console: enable **Developer Mode** (Dev Home) and set **Game** as the resource mode, so
   `expandedResources` really gives the game the full RAM.
2. Open the **Device Portal** (`https://<console-ip>:11443`) -> **My games & apps -> Add**.
3. Upload `horizon-dev.cer` first if the portal asks for it, then the single `.msix`.
4. Start Horizon. Nothing is copied by hand, no USB stick: the game reads its data straight from its
   own install folder (`Package::Current().InstalledLocation()\resources`). Saves, options and logs
   go to `LocalState` (`logs/`).

Developer override: a `resources` folder in `LocalState` is used when the package has none.

## Files

| Path | What |
|---|---|
| `crates/horizon-xbox` | the staticlib; C ABI `horizon_xbox_*` in `crates/horizon-client/src/xbox_main.rs` |
| `crates/horizon-client/src/game/xbox_input.rs` | pad state and rumble, read by `game/pad.rs` |
| `third_party/winit/src/platform_impl/uwp` | winit backend for the CoreWindow |
| `packaging/xbox/src` | C++/WinRT shell (`App.cpp`) and the C header (`horizon_xbox.h`) |
| `packaging/xbox/Package.appxmanifest` | Xbox-only manifest, `expandedResources` |
| `tools/xbox_asset_tool.py` | finds your install, runs `horizon-prepare`, optionally uploads to the private repo |
