# Horizon on Xbox Series S

Unofficial UWP port: the Rust game (`crates/horizon-xbox`, a staticlib) linked into a small
C++/WinRT CoreWindow shell (`packaging/xbox`). It runs in Xbox **Developer Mode** (sideloaded),
not from the Store. DirectX 12 is used for rendering.

> Status: the GitHub build is green - it compiles the Rust game for UWP, links it into the shell and packs
> **one** signed `.msix` with the game data inside (about 460 MB); the artifact `horizon-xbox-msix` is ready
> to install. It has not been started on a console yet: if the console answers the launch with
> `0x8027025B`, read section 4 before anything else.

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

## 4. If it does not start

A UWP app that dies before its view runs is reported by the console only as
`E_APPLICATION_ACTIVATION_EXEC_FAILURE` (`0x8027025B`, "Failed to launch the application"); it says
nothing about where it stopped. The shell therefore writes one line per startup step to
`LocalState\horizon-xbox-shell.log`, beside the game's own log.

`tools/xbox-deploy.sh` talks to the Device Portal of a console in Developer Mode (no credentials
needed there) and does the whole round trip:

```sh
export XBOX=<console-ip>
tools/xbox-deploy.sh state                      # is an install running, is Horizon installed
tools/xbox-deploy.sh install dist/Horizon-Xbox-0.4.8.0-x64.msix dist/horizon-dev.cer
tools/xbox-deploy.sh launch                     # then read LocalState
tools/xbox-deploy.sh logs                       # list LocalState
tools/xbox-deploy.sh logs horizon-xbox-shell.log
```

Two things the console reports as that same `0x8027025B`, and both bit this port:

* **The apartment.** `ICoreApplication::Run` - what `CoreApplication::Run` calls - needs the
  *multithreaded* apartment. In a single-threaded one (`init_apartment(apartment_type::single_threaded)`)
  it fails before the view is ever created.
* **An `App` class the OS cannot activate.** The manifest's `EntryPoint="Horizon.App"` must name a real
  runtime class: `src/App.idl` declares it, and the build compiles the generated `module.g.cpp`
  (`WINRT_GetActivationFactory` -> `winrt_make_Horizon_App`) plus the `App.g.cpp` that `src/App.cpp`
  includes.

## Files

| Path | What |
|---|---|
| `crates/horizon-xbox` | the staticlib; C ABI `horizon_xbox_*` in `crates/horizon-client/src/xbox_main.rs` |
| `crates/horizon-client/src/game/xbox_input.rs` | pad state and rumble, read by `game/pad.rs` |
| `third_party/winit/src/platform_impl/uwp` | winit backend for the CoreWindow |
| `packaging/xbox/src` | C++/WinRT shell (`App.cpp`) and the C header (`horizon_xbox.h`) |
| `packaging/xbox/Package.appxmanifest` | Xbox-only manifest, `expandedResources` |
| `tools/xbox_asset_tool.py` | finds your install, runs `horizon-prepare`, optionally uploads to the private repo |
| `tools/xbox-deploy.sh` | Device Portal: state, install, launch, read `LocalState` logs in one script |
