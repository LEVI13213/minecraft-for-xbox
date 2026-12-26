# Horizon Xbox — exakter Stand (2026-12-01 23:45 CET)

## Deployed / running
- Xbox (Pixel-10-Hotspot, IP wechselt! zuletzt **10.56.151.29:11443**, wlo1 10.56.151.69/24): **0.5.31.0 installiert**, Prozess läuft nicht (zuletzt sauber bis 13:10:52 "saved on suspend", 0× 0x887A0005 ohne Shader-Pack).
- `horizon-graphics.txt` in LocalState wurde gelöscht → `pickedShaderPack` leer → **kein Pack aktiv = stabil**. Upload von Root-Dateien nach `\LocalState` über Portal ist broken (DELETE ok, POST 200 aber Datei fehlt / früher HTTP 500 "File move failed") → Pack-Wechsel nur ingame via Pad-Menü.
- 0.5.31-Fantasy-Crash: In-game-Wechsel auf Fantasy baut Pack synchron auf Render-Thread (12:12:41) → TDR 0x887A0005 → Recovery innerhalb 60 s → "lost again after recovery" → **Crash**. Danach GPU gewedged (nur "Microsoft Basic Render Driver") → **Xbox-Reboot nötig** (xbox-deploy.sh reboot → /api/control/restart).

## Fixes auf main (origin/main = caf998f, lokal 9db4801)
1. `game.rs recover_device()`: UWP → **nie** Err nach 60 s; stattdessen 1 s Backoff + Retry; `build_renderer` in Retry-Loop (60×2 s). Desktop-Verhalten unverändert.
2. `wgpu-hal dx12/mod.rs`: `PSO_PACE_EVERY 4→2` (leere Command-List alle 2. PSO; Keepalive-Thread weiterhin alle 500 ms in device.rs).
3. `xbox_ime.rs`: i8→u8-Buffer-Fix (E0308); `show()` liefert jetzt bool; PENDING_DEFAULT = alter Feldinhalt (replace via Backspace+Text in pad_menu.rs:1452/2424).
4. `App.cpp`/`horizon_xbox.h`: `horizon_xbox_show_ime` → `bool` (IME wirklich geöffnet?), CoreTextEditContext+InputPane auf UI-Thread; Rust fällt sonst auf Horizon-OSK zurück.

## CI
- `.github/workflows/build.yml`: push auf alle Branches + workflow_dispatch (version default **0.5.32.0**, embed_resources default "false" → push-Builds NICHT spielbar).
- Playable Build: `gh workflow run build.yml -f version=0.5.32.0 -f embed_resources=true`.
- Letzter dispatch 46755071559 (0.5.32) **FAILED** beim Link: `__imp_horizon_xbox_show_ime` unresolved (Shell/Rust-Signatur-Mismatch zw. Commits). Push-Build 46761765033 (mit neuem IME-Commit) läuft (8 min).
- Artifact-Download (gh run download hängt bei 460 MB): `curl -sL -H "Authorization: token $(gh auth token)" -o a.zip https://api.github.com/repos/LEVI13213/minecraft-for-xbox/actions/artifacts/<id>/zip` → zip enthält `Horizon-Xbox-<ver>-x64.msix` (auspacken!). /tmp ist 5,8 GB tmpfs → vorher löschen.
- Schnelle Datei-Updates auf main ohne git-push (push hängt an 1,9 GB .git): GitHub-Contents-API PUT mit base64 (siehe Skript-Historie; Payload via Python-urllib, `curl -d` = "Argument list too long").

## Tools
- `tools/xbox-deploy.sh` (XBOX=<ip>): state/install/launch/stop/uninstall/logs [file]/gamelog (neueste .gz)/procs/killstale/shot/reboot. Portal HTTPS :11443, curl -k, CSRF-Token-Cookie + X-CSRF-Token-Header für Writes. gamelog liest neueste `logs/*.log.gz`, sonst `latest.log` (frischer Start schreibt latest.log).
- `/tmp/xbox-upload.sh` / manuelles POST: `path` braucht führendes `\` (z. B. `\LocalState\shaderpacks\VanillaPlus`); Root-Dateien in `\LocalState` gehen NICHT.
- `/tmp/monitor.sh` (PID 113347): loggt pro 60 s procs+Errors nach /tmp/monitor.log.
- `gemini_ctl.py` (/home/levi/gemini-ctl/): `status` / `attach file.zip` / `ask --file msg.txt` / `read --last N`; Chat-ID 0a737cbcf99b6d63. ZIP der Projektzustands: /tmp/horizon-state.zip (veraltet, refresh bei Bedarf).
- `horizon-ctl` (crates/horizon-client/src/bin/horizon-ctl/): control socket auf Xbox-LAN (0.0.0.0 auf UWP), Endpoint-Datei `AC\Temp\horizon-control.json`; Kommandos: open, wait-for, screenshot, pad, key, type, options-set (z. B. pickedShaderPack), logs, screenshot-sequence u. a.
- Lokaler UWP-Check (~2 min, OK): `CC/CXX_x86_64_uwp_windows_msvc=$PWD/packaging/xbox/ci/fake-cc.sh AR_...=fake-ar.sh CRATE_CC_NO_DEFAULTS=1 cargo check -p horizon-xbox --target x86_64-uwp-windows-msvc -Z build-std=std,panic_abort` (setsid/nohup, sonst wird es gekillt; ohne CRATE_CC_NO_DEFAULTS schlagen ring/libmimalloc-Buildscripts fehl).
- Shader-Pack-Check: `cargo run -q -p horizon-shader-api --bin horizon-shader -- check xbox-assets/shaderpacks/<Pack>`.

## Shader-Packs — Stand 2026-12-02 15:05 (Werkstatt mit Gemini, Chat "Shader Pack Maker for Horizon Xbox")
- Alle drei Packs neu geschrieben und VALIDIERT (`horizon-shader check` = ok über default/min/max aller Optionen):
  - `VanillaPlus` sha256 95126909…: sky 502 expr, vertex 291, material 1099/9 reads, post 546/13 reads. Neu: materials 10 (Laub, translucent) + 11 (Bodenpflanzen), 3 `[[lights]]`, Anker-Wind im Vertex-Pass, Albedo-Rolloff ≤0.95, 6-Tap-PCF + Himmels-Fülllicht (min 0.22), selektiver Bloom (>1.0, 0.28) + Knie 0.86→0.95 Tonemap.
  - `Performance` sha256 a5e86799…: sky 239, vertex 180, material 756/2 reads, KEINE post/reflection, shadow 64, 1 Schatten-Tap.
  - `Fantasy` sha256 1069734c…: sky 798, vertex 402, material 1297/9, weather 318, post 896/13. God-Rays additiv ≤0.08 nur bei tiefer Sonne + depth_at-Sky-Maske, Grading im Post.
- Bündel: `horizon-shaderpacks.zip` (20 Dateien, 20.8 KB) im Repo-Root.
- Pflichtregeln umgesetzt: kein `pow` ohne `max(x,1e-4)`, kein `normalize(0)` (fn_safe_normalize), Anker `w=lokale Höhe²`, Laub an Blockgrenzen (fract y <0.02 / >0.98) fix, Blätter/Blumen Distanz-Fade 48→80 (Fantasy 52→88).
- WICHTIG: `post`-Sampler heißt `linear_sampler` (Gemini riet `scene_sampler` → Compilerfehler, korrigiert).
- NOCH NICHT auf Hardware getestet → Phase 3.

## Shader-Packs API-Notiz (alte Sektion)
- API 0.1; manifest horizon-shaders.toml; group 3 bindings fix (11 opaque_color filterable:false → textureLoad mit Clamp); vertex.wgsl muss `input.position + offset` zurückgeben; post alpha=1.0; pow→pow(max(x,0.0001),y); shadow resolution=1024 distance=96 (Series S).
- Packs werden beim Start geseeded (skip wenn Dir existiert) und **lazy beim Wechsel ingame gebaut** → TDR-Risiko (gefixt via Retry, nicht via Crash).

## Offene Baustellen
- 0.5.32 playable Build abwarten (neuer dispatch nötig nach grünem push-build), deployen, 5× Start-Stabilität mit VanillaPlus testen.
- Native Tastatur: CoreTextEditContext+InputPane (kein xgameruntime nötig); xgameruntime.dll-Load (0x7e) war Sackgasse. Test ob InputPane auf Xbox-immersive wirklich aufgeht, sonst OSK-Fallback (Face::Regular, war "leere Zellen" mit Face::Medium).
- PSO-Disk-Cache (ID3D12PipelineLibrary1) gegen Startup-TDR (~4–6 s Pipeline-Creation; DXC via LoadPackagedLibrary aus Package-Root, SDK-dxil.dll).
- Root-Config-Upload (\LocalState) fixen oder ingame lassen.

## 2026-12-02 22:10 — Crash/Lag-Analyse nach 0.5.33-Install (Console 10.56.151.29)
- 0.5.33.0 Install klappte nur nach **uninstall zuerst** (HF 0x80070070 = "not enough space": ALT+NEU passen nicht; Dev-Home-Status bleibt bei 200 hängen, package list zeigt noch die alte Version). Nach Reinstall bleibt der WDP-Status minutenlang 200 und `launch` gibt 0x80070002/0x8007E000 — **kurz warten + Console neu starten** half.
- **Ursache 1 (Crash): wgpu-hal-DX12-Keepalive.** `pace_pipelines()` hat alle 2 Pipelines dieselbe Command-Liste Reset+Execute't (⇒ Liste in der Queue, während Reset), `Device::drop` zerstörte Liste+Allocator mit offenen Submissions. Xbox = DEVICE_REMOVED (0x887A0005) mitten im Startup (110 PSOs, 4,1 s, keine Pack-Wechsel nötig). Fix committet `bca86bf`: Keepalive-Thread publiziert Fence-Value, `pace_pipelines` wartet nur, `Drop` wartet auf die offene Value, keine Reset mehr. Ist der Device danach weg, landet der Neuaufbau wegen `last_device_recovery`-5-s-Guard in `recover_device` als `Ok(())` → Frame läuft auf lost Device → `Surface::configure: Invalid surface` → Crash-Report `crash-2026-12-02_13.01.46-client.txt`.
- **Ursache 2 (Crash): recover_device-Härtung.** Der 5-s-Guard muss warten statt Ok() liefern; `build_renderer`-Fehler in der Retry-Schleife müssen zwischen Versuchen weiter versuchen, wenn `Graphics device lost`.
- **Lag:** hängt im selben log zusammen (Rebuild auf lost device, CPU-Fallbacks, Software-Adapter). Nach Fix neu messen.
- Zustand Console 22:10: 0.5.33.0 aktiv (aber **alte Packs eingebettet**, 24129 B), `pickedShaderPack` leer, HDR aus, 12 Bundles, targetFps 120 — **Console GPU kann durch den 13:01-Crash erneut geklemmt sein** („Integrierte GPU" 12:52-Run war ein WDP-Problem, erste 0.5.33-Zeile zeigte Basic Render Driver).
- Build 0.5.34.0 (`46970871991`) läuft mit dem Fix.
- 0.5.35.0 (beide Fixes, getestet-lokal: `cargo check -p horizon-xbox` UWP ok) heruntergeladen `/tmp/msix35/f.zip` → `/tmp/msix35/ext/`. Download-Falle: der Hotspot-Link schneidet GitHub-Artifact-Downloads ab; Workaround `/tmp/msix35/dl.py START END` (holt pro Aufruf frische SAS, 58-MB-Chunks, danach `cat c_* > f.zip`).
- Install läuft nur: uninstall → (15 s) → install → ggf. Console neu starten. Nach dem Uninstall wurde der WDP wieder unerreichbar (Ping ja, 11443 zu) → **Console per Power-Taste hart neu starten**, dann erneut install.

## 2026-12-03 14:30 — ECHTE URSACHE des "Freeze nach present" gefunden
- **Kein Present-Deadlock.** Die boot-trace zeigt `begin present` **und** `end present` (Present kehrte zurück). Der Prozess lief weiter, aber:
- Direkt nach `submitting the first frame` kam `Map buffer failed: 0x887A0005 (device suspended)` → `the graphics device was lost (Unknown: Device is lost)`. Das Device (D3D12) wurde vom GPU-Watchdog **suspendiert** (TDR) — CPU-only-Phase (Build/erste Frame-Vorbereitung zu lang) oder Carry-over von früheren TDRs.
- Danach schlugen alle Frames auf dem suspendierten Device fehl (`Horizon: frame failed` ×100/s), alte 0.5.42-derivat **hing im Swapchain/Wait**, die Composite des CoreWindow zeigte weiter das Standbild.
- 0.5.43 hatte zusätzlich `HORIZON_DX12_PRESENT_QUEUE=own` (`present-queue-own` Switch) — noch nicht isoliert getestet.
- Fix 0.5.44: `Renderer::recover_lost_device()` (Rebuild aus `Rebuild`-Blueprint: neu geöffnetes Device, neue Pipelines, Shader aus `dx12::disk_cache`) + Loading-Screen ruft es bei `device_lost`, max. alle 5 s. `wgpu-hal dx12` bekommt `removed_reason()` (HRESULT von `GetDeviceRemovedReason`).
- Tools: Switch-Dateien in LocalState (per Portal-Upload) wirken erst beim nächsten Start; `presentMode.txt=fifo`, `no-keepalive`, `frame-watchdog` (25 s), `boot-trace`, `present-queue-own` sind derzeit alle vorhanden → vor echten Messungen löschen.
- Portal: `tools/xbox-deploy.sh` funktioniert; 43 MB msix in ~2 Chunks direkt (nicht `/tmp/deploy.sh`, das scannt `workflow_runs` und hängt bei laufenden Builds).

## 2026-12-03 20:15 — Drei belegte Kandidaten für "Start hängt / Crash nach dem ersten Present"

Gerät war seit dem Reboot (17:35, 192.168.2.88) offline; alles Folgende ist am Code belegt,
nicht am Gerät gemessen:

1. **Boot-Paint-Thread wird zu früh gestoppt** (`game/loading_screen.rs`, `resumed()`): nach
   `loading_renderer(...)` (baut alle 110 Pipelines) wird der GDI-Repaint-Thread gestoppt,
   obwohl der erste wgpu-Frame erst danach kommt. Kommt Present nicht sofort durch, malt niemand
   mehr. Kandidat: erst im `Ok(true)`-Zweig von `Loading::draw` stoppen.
2. **Pipeline-Bau blockiert den UI-Thread**: `loading_renderer`/`build_renderer` rufen
   `pollster::block_on(Renderer::new(...))` im Event-Loop-Thread; Log: "pipelines 110 in 5887 ms,
   of which the driver's pipeline state 3361 ms" → ~6 s keine Fenster-/Compose-Nachrichten.
3. **Erststart immer HDR10-PQ**: `hdr::output(caps)` wählt die HDR-Ausgabe nur aus den
   Display-Capabilities, obwohl der Lade-Renderer mit `Graphics::default()` (HDR off) gebaut wird;
   `hdr:false` ändert das Log nicht (das Log zeigt nur die Swapchain-Fähigkeit).

Schalter für den nächsten Gerätelauf (Dateien in LocalState, vor dem Start hochladen):
`submit-trace` (submit-trace.txt, jede Stufe sofort geflusht), `first-frame-wait` (GPU-Wartezeit
nach dem ersten Present), `sdr-title` (setzt HORIZON_HDR_OUTPUT=none → keine HDR-Ausgabe),
`boot-trace`. Zyklus: `/tmp/xbox_cycle.sh <IP>` — installiert 0.5.51, setzt die Dateien,
startet 3x kalt und druckt submit-trace.txt + Log-Ende.

Stand: 0.5.51 (`ac00acc`) gebaut, MSIX unter /tmp/dps/x/. Per-Frame-Dateischreiben entfernt
(0.5.48), checks-Workflow grün (check_public_tree.py erlaubt die Android-Host-Dateien des Ports).

## 2026-12-26 — Ursache bewiesen, Spiel läuft in der Welt (0.5.54.0 + SDR)

- `0.5.53` hatte zwei Probleme: (1) Push-Build ohne `embed_resources=true` → startete in `no_resources.rs`, (2) Commit `2bf04c2` fügte 2 leere Extra-Presents nach dem ersten Frame ein (überschrieb den Frame mit schwarzen Backbuffern) und committete 6 stray `.rs`-Dateien im Repo-Root. In `0.5.54` (`c403eb8`) behoben.
- `0.5.54.0` (`embed_resources=true`, Run `51873067199`, 446 MB MSIX) auf `10.117.15.29` getestet:
  - **Ohne `sdr-title` (HDR10-PQ)**: Startete bis `world renderer ready` (8.5 s) und crashte ~8 s nach Handoff mit `Map buffer failed ... (0x887A0005)` (GPU suspended / TDR).
  - **Mit `sdr-title` (`HORIZON_HDR_OUTPUT=none`)**: 0× `0x887A0005`, 0× Device Loss, Loading Screen in 4.8 s, World Renderer in 7.1 s, Audio + Vorbis-Musik aktiv, integrierter Server 26.3 gestartet, Spieler `Player04456` in der Welt gespawnt (1.4 GB Working Set).
- Permanenter Fix in `0.5.55`:
  - `crates/horizon-client/src/xbox_main.rs`: SDR (`HORIZON_HDR_OUTPUT=none`) ist auf Xbox Series S jetzt **Standard**; HDR kann zum Testen per `LocalState\hdr-title`-Datei aktiviert werden.
  - `crates/horizon-client/src/game/xbox_ime.rs`: `probe()` loggt nur noch einmal (`std::sync::Once`) statt jeden Frame (~3.000 Zeilen/min).
