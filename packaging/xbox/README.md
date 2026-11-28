# Horizon on Xbox Series S

Unofficial UWP port: the Rust game (`crates/horizon-xbox`, a staticlib) linked into a small
C++/WinRT CoreWindow shell (`packaging/xbox`). It runs in Xbox **Developer Mode** (sideloaded),
not from the Store. DirectX 12 is used for rendering.

> Status: it runs on an Xbox Series S. The GitHub build is green - it compiles the Rust game for UWP,
> links it into the shell and packs **one** signed `.msix` with the game data inside (about 460 MB); the
> artifact `horizon-xbox-msix` installs from the Device Portal and starts to the title screen - the
> title screen renders, its music plays - with DirectX 12 on the console's GPU (`SraKmd_arden`). The
> three failures that stood in the way - `0x8027025B`, the WinRT entry point, and a stack overflow
> inside the DX12 driver - are section 4, beside the refused launch (`0x80070BFD`) a stale process
> record causes. The fourth is not in the port at all: without the console's **Treat UWP apps as
> games by default** the console kills the title about forty seconds in (section 3).

Mojang's files are **never** part of this repository or of the build. You add your own.

![Horizon on the console: the Minecraft Rust Edition title screen, rendering with DirectX 12 on
`SraKmd_arden`](title-screen.jpg)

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

1. Console: enable **Developer Mode** (Dev Home).
2. **Treat UWP apps as games by default.** In the portal, **Settings -> Preferences -> Treat UWP apps
   as games by default** = *true*, then restart the console (`tools/xbox-deploy.sh reboot`, or the
   portal's power menu). Without it a UWP app in Developer Mode runs with the resources of an *app*
   instead of a title, and the console **kills Horizon about forty seconds after launch** - right
   after the title screen appears - with no crash record at all: no `panic.log`, no WER report, no
   exception in the shell log. What gives it away is the console's memory: at the moment of death
   the process has reached about 1 GB of private working set and `AvailablePages` (see
   `/api/resourcemanager/systemperf`) has fallen from about 500 MB to a few dozen MB. With the
   preference set, the same start sits at a steady 770 MB and plays on.
3. Open the **Device Portal** (`https://<console-ip>:11443`) -> **My games & apps -> Add**.
4. Upload `horizon-dev.cer` first if the portal asks for it, then the single `.msix`.
5. Start Horizon. Nothing is copied by hand, no USB stick: the game reads its data straight from its
   own install folder (`Package::Current().InstalledLocation()\resources`). Saves, options and logs
   go to `LocalState` (`logs/`).

`tools/xbox-deploy.sh shot [file.png]` takes a screenshot of the console through the portal
(`GET /ext/screenshot`), which is the only way to see what a title that reports nothing is doing.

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
tools/xbox-deploy.sh install dist/Horizon-Xbox-0.4.9.0-x64.msix dist/horizon-dev.cer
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

A death *after* the view runs is not reported at all: the launch returns 200, the log stops mid-start
and the process is simply gone. Two of those, and how they were found:

* **The activation command line.** A UWP process is started by the OS, so `std::env::args()` is the
  activation line (`-ServerName:App.AppX….mca`), not the player's options. `Options::read` parses it as
  game options and dies on the first flag (`game/launch_options.rs`, `Options::command_line`).
* **The stack.** `horizon-xbox-shell.log` is the only place a native fault can be seen: the game's
  logger hands records to a writer thread, and the UWP std is built with `panic_abort`, so nothing
  either side queued survives the abort. With the shell logging faults (`__try/__except` on the game
  thread, plus a vectored handler resolved from `kernelbase.dll`, which the UWP headers do not declare),
  the start ended in

  ```
  !!! exception on the game thread: code 0xC00000FD at … in C:\Windows\SYSTEM32\newbe_xs.DLL
  ```

  `0xC00000FD` is `STATUS_STACK_OVERFLOW` and `newbe_xs.dll` is the console's DirectX 12 user-mode
  driver, so the overflow was inside adapter enumeration - the first place the game talks to the driver.
  The shell starts the game thread with `std::thread`, which asks for the image's default stack, and the
  default was 1 MB. `HorizonXbox.vcxproj` now sets `/STACK` to 64 MB (a reserve, committed as used), and
  `RUST_MIN_STACK` gives the threads Rust starts the same room.

`tools/xbox-cycle.sh` is the whole loop in one command: download the newest artifact, install, launch,
and print the shell log, the game log and `panic.log`.

### A start that is refused: `0x80070BFD` / `0x80070BFE`

The console refuses to start a title whose previous process record is still there, with
`Failed to launch the application` and `ErrorCode -2147021827` (`0x80070BFD`) or `-2147021826`
(`0x80070BFE`). The record outlives the process: it shows as `HorizonXbox.exe` with
`IsRunning : false` and a working set of a few kilobytes, and it holds the title's GPU memory. The
Device Portal's per-process kill (`DELETE /api/taskmanager/process?pid=…`) answers `200` and does
clear it - but not always at once, and `stop` (`DELETE /api/taskmanager/app?…&forcestop=yes`) answers
`400` while it is there.

```sh
tools/xbox-deploy.sh procs        # HorizonXbox.exe <pid> stale
tools/xbox-deploy.sh killstale
tools/xbox-deploy.sh launch
```

When the record does not go away, restart the console (`tools/xbox-deploy.sh reboot`). That is a
restart of a console in Developer Mode, never a change of mode, and it cleared a wedge this port hit
once: the launch hung on the activation (`curl` timed out with no response) until the reboot.
`tools/xbox-cycle.sh` kills a stale process before every launch and reboots once when a launch is
refused.

### The prepared data file is not written on UWP

`horizon-data.bin` (the prepared folder's small files in one file) lives in the resources root, which
on UWP is the package's own install folder. The console's `S:` folder answers the write probe - it
lets an empty `.horizon-write-probe` be created - but refuses `horizon-data.bin` itself with
`Access is denied. (os error 5)`, after the whole folder has been read. `write_prepared_files` skips
the write on UWP (`game/resource_load.rs`) instead of failing every start; a start reads the folder,
as it did before that file existed.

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
| `tools/xbox-cycle.sh` | the deploy-and-look loop: newest artifact, install, launch, print the logs |

`tools/xbox-deploy.sh` also has `procs` (the console's HorizonXbox.exe processes), `killstale` (kill
one left behind by a refused launch), `reboot` (restart the console, still Developer Mode),
`gamelog` (the newest game log, rolled or live) and `shot` (a screenshot of the console).
