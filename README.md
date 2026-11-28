<p align="center">
  <img src="docs/media/icon-256.png" width="128" alt="Horizon on Xbox">
</p>

<h1 align="center">Horizon on Xbox</h1>

<p align="center">
  Unofficial Xbox Series S/X port of Horizon — Minecraft: Java Edition rewritten in Rust.<br>
  Runs sideloaded in Developer Mode; DirectX 12.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2EA043" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/Xbox-Series%20S%2FX-107C10?logo=xbox&logoColor=white" alt="Xbox Series S/X">
  <img src="https://img.shields.io/badge/Minecraft-Java%2026.3-5D9C3F" alt="Minecraft Java 26.3">
  <img src="https://img.shields.io/badge/Rust-DEA584?logo=rust&logoColor=white" alt="Rust">
  <img src="https://img.shields.io/badge/DirectX%2012-0078D4" alt="DirectX 12">
  <a href="https://github.com/LEVI13213/minecraft-for-xbox/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/LEVI13213/minecraft-for-xbox/build.yml?label=build" alt="Build"></a>
</p>

---

> ### Status
> **It runs on an Xbox Series S.** The title screen renders — its music plays — with DirectX 12 on the
> console's GPU (`SraKmd_arden`). The GitHub build is green: it compiles the Rust game for UWP, links it
> into a small C++/WinRT shell and packs **one** signed `.msix` with the game data inside.
>
> **Before you launch, set the console's "Treat UWP apps as games by default" to `true`** (Device Portal →
> Settings → Preferences), then restart the console. Without it a UWP app runs with the resources of an
> *app* instead of a title, and the console **kills Horizon about forty seconds after launch** — right
> after the title screen appears, with no crash record at all. With the preference set, the same start
> sits at a steady ~770 MB and plays on.

![Horizon on the console: the Minecraft Rust Edition title screen, rendering with DirectX 12 on `SraKmd_arden`](packaging/xbox/title-screen.jpg)

## What this is

An unofficial **UWP port of Horizon** to the Xbox Series S/X. The Rust game is compiled as a
`staticlib` (`crates/horizon-xbox`) and linked into a small C++/WinRT `CoreWindow` shell
(`packaging/xbox`). It runs in Xbox **Developer Mode** (sideloaded), never from the Store, and
renders through **DirectX 12**.

Horizon itself is *Minecraft: Java Edition written in Rust* — see [Credits](#credits).

**None of Mojang's files are in this repository.** You add your own, from your own legal copy of
Minecraft (see [Quick start](#quick-start)).

## Requirements

- An **Xbox Series S or X** in **Developer Mode**.
- A **PC** to build the game files and (optionally) the package.
- **Minecraft: Java Edition**, version **26.3** (the version pinned in `research-lock.json`), installed
  and started at least once in Prism Launcher (native or Flatpak), the official launcher, or MultiMC.
- **Rust** (nightly, with `rust-src`) for the game; **Python 3** (standard library only) for the resource
  tool. The build also fetches a **JDK** into `~/.local/jdk` if your machine has none.
- The UWP build toolchain lives in the GitHub Actions workflow — you normally do **not** build the
  `.msix` locally.

## Quick start

There are two tracks: build the game files on your PC, then get the `.msix`.

### (a) Build the game files on your PC

With Minecraft 26.3 installed once on this machine, run:

```sh
python3 tools/xbox_asset_tool.py            # opens a local page at http://127.0.0.1:8765
python3 tools/xbox_asset_tool.py --auto     # no page: find, prepare, done
```

The tool looks in the usual places (`~/.var/app/org.prismlauncher.PrismLauncher/data/PrismLauncher`,
`~/.local/share/PrismLauncher`, `~/.minecraft`, the Flatpak launcher, MultiMC), picks the `client.jar`
and the sound store of the pinned version itself, builds `horizon-prepare` if needed, and creates
**everything the game needs** — `horizon-resources.json`, block data, registries, textures and sounds
(about 700 MB, ~28,000 files) — in `xbox-assets/resources/` (gitignored). **Mojang's files are never
committed.**

`--upload` zips the result and attaches it to a release `xbox-resources` of **your own private** GitHub
repository, which the build downloads and packs into the `.msix`. Public repositories are refused:

```sh
python3 tools/xbox_asset_tool.py --auto --upload   # your PRIVATE repo only
```

### (b) Get the `.msix`

Build it with the **GitHub Actions** workflow (see [Build](#build)), or grab a `.msix` release asset if
one is published. You end up with:

- `Horizon-Xbox-<version>-x64.msix` — the package (about 450 MB when the game data is embedded), and
- `horizon-dev.cer` — the certificate to trust it.

## Put the game files on the console

1. On the console, enable **Developer Mode** (Dev Home).
2. Set **Treat UWP apps as games by default** to `true`, then restart the console
   (`tools/xbox-deploy.sh reboot`, or the portal's power menu). See [Status](#status).
3. Open the **Device Portal** at `https://<console-ip>:11443` → **My games & apps → Add**.
4. Upload **`horizon-dev.cer` first** if the portal asks for it, then the single `.msix`.
5. Start **Horizon**. Nothing is copied by hand and no USB stick is needed: the game reads its data
   straight from its own install folder (`Package::Current().InstalledLocation()\resources`). Saves,
   options and logs go to `LocalState` (`logs/`).

*Developer override:* a `resources` folder placed in `LocalState` is used when the package ships none.

`tools/xbox-deploy.sh shot [file.png]` takes a screenshot of the console through the portal
(`GET /ext/screenshot`) — the only way to see what a title that reports nothing is doing.

## Build

The repository builds with **GitHub Actions** (`.github/workflows/build.yml`):

- **Push** to any branch or PR, or go to **Actions → build → Run workflow** (you can set the package
  version there).
- The workflow downloads `xbox-resources` from your private repo (if any), builds the Rust `staticlib`
  and the C++/WinRT shell, and packs **one** `.msix` that contains the game *and* its data as app
  content.
- Download the artifact **`horizon-xbox-msix`**: `Horizon-Xbox-<version>-x64.msix` and
  `horizon-dev.cer`.

Without the private release (or in a public repository) the `.msix` is built **without** game data; the
build log says so.

## Troubleshooting

A UWP app that dies before its view runs is reported by the console only as
`E_APPLICATION_ACTIVATION_EXEC_FAILURE` (`0x8027025B`, "Failed to launch the application") with no hint
of where it stopped. The shell writes one line per startup step to
`LocalState\horizon-xbox-shell.log`, beside the game's own log — read those first.

- **`0x8027025B` (activation failure).** Two causes bit this port: the apartment (`ICoreApplication::Run`
  needs the *multithreaded* apartment — a single-threaded one fails before the view exists) and a
  manifest `EntryPoint="Horizon.App"` that must name a real runtime class (`src/App.idl` declares it).
  A death *after* the view runs is not reported at all: the launch returns 200 and the process is gone.
- **`0x80070BFD` / `0x80070BFE` (refused launch).** A stale process record from a previous start blocks
  the next one and holds the title's GPU memory. Clear it and launch again:
  ```sh
  tools/xbox-deploy.sh procs        # HorizonXbox.exe <pid> stale
  tools/xbox-deploy.sh killstale
  tools/xbox-deploy.sh launch
  ```
  If it will not go away, restart the console with `tools/xbox-deploy.sh reboot`.
- **Killed ~40 s in / ~1 GB (no crash).** This is the console's *Treat UWP apps as games by default*
  setting missing — not the port. Enable it and restart (see [Status](#status)).
- **The prepared data file is not written on UWP.** `horizon-data.bin` lives in the package's read-only
  install folder; the console refuses the write (`Access is denied. (os error 5)`).
  `write_prepared_files` skips it on UWP instead of failing every start — the game reads the folder as
  before.

`tools/xbox-deploy.sh` talks to the Device Portal of a console in Developer Mode (no credentials needed
there) and does the whole round trip:

```sh
export XBOX=<console-ip>
tools/xbox-deploy.sh state                      # is an install running, is Horizon installed
tools/xbox-deploy.sh install dist/Horizon-Xbox-0.4.9.0-x64.msix dist/horizon-dev.cer
tools/xbox-deploy.sh launch                     # then read LocalState
tools/xbox-deploy.sh logs                         # list LocalState
tools/xbox-deploy.sh logs horizon-xbox-shell.log
```

## Tools

| Tool | What it does |
|---|---|
| `tools/xbox_asset_tool.py` | Finds your Minecraft install, runs `horizon-prepare`, and builds `xbox-assets/resources/`; `--auto` skips the page, `--upload` attaches to your private repo. |
| `tools/xbox-deploy.sh` | Device Portal round trip: `state`, `install`, `launch`, `logs`, `procs`, `killstale`, `reboot`, `shot`, `stop`, `uninstall`. |
| `tools/xbox-cycle.sh` | The whole loop in one command: newest artifact → install → launch → print the shell log, the game log and `panic.log`. |

## Legal

This is an **unofficial** port. It is **not affiliated with, endorsed by, or sponsored by** Mojang,
Microsoft, or the Horizon project. "Minecraft" is a trademark of Mojang Synergies AB / Microsoft.

**No Minecraft files are in this repository** — Mojang's assets are never committed or redistributed
here. You must have your **own legal copy** of Minecraft: Java Edition (version 26.3) and use the
resource tool to generate the game data from it.

## Credits

- **Horizon** by [Rayan-XOO/horizon](https://github.com/Rayan-XOO/horizon) — the Rust reimplementation
  of Minecraft: Java Edition this port builds on.
- This project is licensed under the **MIT** license — see [LICENSE](LICENSE).

---

- The **Android port** also lives in this tree; see [README.android.md](README.android.md).
- For the deep dive into the port (assembly tricks, the DX12 stack-overflow hunt, the file layout),
  see **[packaging/xbox/README.md](packaging/xbox/README.md)**.
