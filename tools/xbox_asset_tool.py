#!/usr/bin/env python3
"""Local resource tool for the Horizon Xbox port (Linux, macOS or Windows; Python 3 standard library only).

One command, nothing to search or drag:

    python3 tools/xbox_asset_tool.py            # page on http://127.0.0.1:8765 with your install preselected
    python3 tools/xbox_asset_tool.py --auto     # no page at all: find, prepare, done
    python3 tools/xbox_asset_tool.py --auto --upload   # ... and hand the result to your private GitHub repo

What it does, on this computer only:
  1. Looks in the usual places for the pinned Minecraft version (research-lock.json): Prism Launcher
     (native, Flatpak), ~/.minecraft, the Flatpak launcher, MultiMC. It finds the client.jar and the
     asset store (sounds) itself and preselects the first match.
  2. Runs Horizon's own `horizon-prepare` on it (it builds it with cargo when needed, and fetches a JDK
     into ~/.local/jdk when your machine has none): that creates horizon-resources.json, the block data,
     the registries, the textures AND the sounds.
  3. Everything lands in  <project>/xbox-assets/resources/  (gitignored, Mojang's files are never committed).
  4. With --upload (or the checkbox) the folder is zipped and attached to a release of YOUR PRIVATE
     repository ("xbox-resources"); the GitHub build downloads it and packs it into the one .msix.
     Public repositories are refused.

The old way still works as a fallback: drop a client jar on the page (textures/sounds only, no
horizon-resources.json; use it only when no install is found).

Options: [--port 8765] [--no-browser] [--minecraft-dir DIR] [--auto] [--upload]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import tempfile
import threading
import webbrowser
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

PROJECT = Path(__file__).resolve().parent.parent
OUT = PROJECT / "xbox-assets" / "resources"
ASSETS_OUT = OUT / "assets"
MAX_UPLOAD = 1 << 30  # 1 GiB: a client jar is ~30 MB; this only stops runaway uploads.


def minecraft_dir_candidates() -> list[Path]:
    home = Path.home()
    env = os.environ.get("HORIZON_MINECRAFT_DIR")
    found = [Path(env).expanduser()] if env else []
    found += [
        home / ".minecraft",
        home / ".var/app/com.mojang.Minecraft/.minecraft",  # Flatpak launcher
        home / ".local/share/PrismLauncher",
        home / ".var/app/org.prismlauncher.PrismLauncher/data/PrismLauncher",
        home / ".local/share/multimc",
        home / "Library/Application Support/minecraft",  # macOS
        home / "Library/Application Support/PrismLauncher",
    ]
    appdata = os.environ.get("APPDATA")  # Windows
    if appdata:
        found += [Path(appdata) / ".minecraft", Path(appdata) / "PrismLauncher", Path(appdata) / "MultiMC"]
    return found


def find_asset_store(override: str | None) -> Path | None:
    """A folder holding indexes/ and objects/."""
    roots = [Path(override).expanduser()] if override else minecraft_dir_candidates()
    for root in roots:
        for store in (root / "assets", root):
            if (store / "indexes").is_dir() and (store / "objects").is_dir():
                return store
    return None


def safe_relative(name: str) -> Path | None:
    """The asset name as a path below the output, or None if it would escape it."""
    if not name or name.startswith("/") or "\\" in name or "\0" in name:
        return None
    parts = name.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return None
    return Path(*parts)


class Job:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.state = "idle"  # idle | running | done | error
        self.log: list[str] = []
        self.fraction = 0.0

    def say(self, line: str) -> None:
        with self.lock:
            self.log.append(line)
        print(line, flush=True)

    def snapshot(self) -> dict:
        with self.lock:
            return {"state": self.state, "log": self.log[-400:], "fraction": self.fraction}


JOB = Job()


def read_version_id(jar: zipfile.ZipFile) -> str | None:
    try:
        with jar.open("version.json") as f:
            data = json.load(f)
    except (KeyError, json.JSONDecodeError):
        return None
    return data.get("id") or data.get("name")


def find_index(store: Path, mc_root: Path | None, version: str | None) -> Path | None:
    indexes = store / "indexes"
    if version and mc_root:
        for root in {mc_root, store.parent}:
            vjson = root / "versions" / version / f"{version}.json"
            if vjson.is_file():
                try:
                    index_id = json.loads(vjson.read_text("utf-8"))["assetIndex"]["id"]
                except (KeyError, ValueError):
                    continue
                if (indexes / f"{index_id}.json").is_file():
                    return indexes / f"{index_id}.json"
    if version and (indexes / f"{version}.json").is_file():
        return indexes / f"{version}.json"
    candidates = sorted(indexes.glob("*.json"), key=lambda p: p.stat().st_mtime, reverse=True)
    return candidates[0] if candidates else None


def extract_jar(jar_path: Path, everything: bool) -> tuple[int, str | None]:
    count = 0
    with zipfile.ZipFile(jar_path) as jar:
        version = read_version_id(jar)
        if not any(n.startswith("assets/minecraft/") for n in jar.namelist()):
            raise ValueError("This is not a Minecraft client jar (no assets/minecraft/ inside).")
        names = [
            n
            for n in jar.namelist()
            if n.startswith("assets/")
            and not n.endswith("/")
            and (everything or n.startswith("assets/minecraft/textures/"))
        ]
        for i, name in enumerate(names):
            rel = safe_relative(name)
            if rel is None:
                JOB.say(f"skipped unsafe entry {name!r}")
                continue
            dest = OUT / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            with jar.open(name) as src, open(dest, "wb") as out:
                shutil.copyfileobj(src, out)
            count += 1
            if i % 200 == 0:
                with JOB.lock:
                    JOB.fraction = 0.45 * (i / max(1, len(names)))
    return count, version


def copy_sounds(store: Path, index_path: Path) -> tuple[int, int]:
    index = json.loads(index_path.read_text("utf-8"))["objects"]
    wanted = {
        name: info
        for name, info in index.items()
        if name == "minecraft/sounds.json" or name.startswith("minecraft/sounds/")
    }
    copied = missing = 0
    for i, (name, info) in enumerate(sorted(wanted.items())):
        rel = safe_relative(name)
        digest = info.get("hash", "")
        if rel is None or len(digest) != 40 or any(c not in "0123456789abcdef" for c in digest.lower()):
            JOB.say(f"skipped bad asset entry {name!r}")
            continue
        src = store / "objects" / digest[:2] / digest
        if not src.is_file():
            missing += 1
            continue
        data = src.read_bytes()
        if hashlib.sha1(data).hexdigest() != digest.lower():
            JOB.say(f"checksum mismatch, skipped: {name}")
            missing += 1
            continue
        dest = ASSETS_OUT / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        copied += 1
        if i % 100 == 0:
            with JOB.lock:
                JOB.fraction = 0.45 + 0.55 * (i / max(1, len(wanted)))
    return copied, missing


def run_job(jar_path: Path, everything: bool, sounds: bool, mc_dir: str | None) -> None:
    try:
        JOB.say(f"Reading {jar_path.name} ...")
        ASSETS_OUT.mkdir(parents=True, exist_ok=True)
        n, version = extract_jar(jar_path, everything)
        JOB.say(f"Extracted {n} files from the jar (version {version or 'unknown'}) to {ASSETS_OUT}")
        if sounds:
            store = find_asset_store(mc_dir)
            if store is None:
                JOB.say(
                    "No Minecraft asset store found (looked in ~/.minecraft, Flatpak, Prism). "
                    "Start Minecraft once from the official launcher, or enter its folder above, "
                    "then drop the jar again. Textures are done; sounds are not."
                )
            else:
                index = find_index(store, store.parent, version)
                if index is None:
                    JOB.say(f"No asset index in {store / 'indexes'}.")
                else:
                    JOB.say(f"Sounds from {index} (store {store}) ...")
                    copied, missing = copy_sounds(store, index)
                    JOB.say(f"Sounds: {copied} copied, {missing} not in the store.")
                    if missing:
                        JOB.say("Missing sounds: start that Minecraft version once so the launcher downloads them.")
        with JOB.lock:
            JOB.fraction = 1.0
            JOB.state = "done"
        JOB.say("Done. Next: see README.md, section Resources.")
    except Exception as exc:  # shown to the person in the page
        JOB.say(f"Error: {exc}")
        with JOB.lock:
            JOB.state = "error"
    finally:
        try:
            jar_path.unlink()
        except OSError:
            pass


# ---------------------------------------------------------------------------------------------
# Automatic mode: find the install, run horizon-prepare, optionally upload for the GitHub build.
# ---------------------------------------------------------------------------------------------
JAVA_MAJOR = 25  # research-lock.json pins it; horizon-prepare says so when it changes
RELEASE_TAG = "xbox-resources"
RELEASE_ASSET = "resources.zip"


def pinned_version() -> str:
    try:
        return json.loads((PROJECT / "research-lock.json").read_text("utf-8"))["minecraft"]["version"]
    except (OSError, KeyError, ValueError):
        return ""


def launcher_roots() -> list[tuple[str, str, Path]]:
    """(label, kind, root): kind 'prism' for Prism/MultiMC roots, 'minecraft' for official game dirs."""
    home = Path.home()
    out: list[tuple[str, str, Path]] = []
    env = os.environ.get("HORIZON_MINECRAFT_DIR")
    if env:
        out.append(("HORIZON_MINECRAFT_DIR", "minecraft", Path(env).expanduser()))
    out += [
        ("Prism Launcher (Flatpak)", "prism", home / ".var/app/org.prismlauncher.PrismLauncher/data/PrismLauncher"),
        ("Prism Launcher", "prism", home / ".local/share/PrismLauncher"),
        ("Prism Launcher (AppImage)", "prism", home / ".local/share/prismlauncher"),
        ("MultiMC", "prism", home / ".local/share/multimc"),
        ("Minecraft launcher", "minecraft", home / ".minecraft"),
        ("Minecraft launcher (Flatpak)", "minecraft", home / ".var/app/com.mojang.Minecraft/.minecraft"),
        ("Minecraft launcher (Flatpak, data)", "minecraft", home / ".var/app/com.mojang.Minecraft/data/minecraft"),
        ("Prism Launcher (macOS)", "prism", home / "Library/Application Support/PrismLauncher"),
        ("Minecraft launcher (macOS)", "minecraft", home / "Library/Application Support/minecraft"),
    ]
    appdata = os.environ.get("APPDATA")  # Windows
    if appdata:
        out += [
            ("Prism Launcher (Windows)", "prism", Path(appdata) / "PrismLauncher"),
            ("MultiMC (Windows)", "prism", Path(appdata) / "MultiMC"),
            ("Minecraft launcher (Windows)", "minecraft", Path(appdata) / ".minecraft"),
        ]
    return out


def detect_installs() -> list[dict]:
    """Every launcher folder that holds the pinned version's client.jar, best first."""
    version = pinned_version()
    found: list[dict] = []
    seen: set[Path] = set()
    for label, kind, root in launcher_roots():
        try:
            root = root.resolve()
        except OSError:
            continue
        if root in seen or not root.is_dir():
            continue
        seen.add(root)
        if kind == "prism":
            jars = sorted(root.glob(f"libraries/com/mojang/minecraft/{version}/minecraft-{version}-client.jar"))
            store = root / "assets"
        else:
            jars = sorted(root.glob(f"versions/{version}/{version}.jar"))
            store = root / "assets"
        if not jars:
            continue
        has_sounds = (store / "indexes").is_dir() and (store / "objects").is_dir()
        found.append(
            {
                "label": label,
                "kind": kind,
                "path": str(root),
                "jar": str(jars[0]),
                "version": version,
                "sounds": has_sounds,
            }
        )
    found.sort(key=lambda f: not f["sounds"])  # a complete install (with the sound store) first
    return found


def find_java_home() -> Path | None:
    """A JDK (javac) of the pinned major version: JAVA_HOME, ~/.local/jdk, the system's."""
    cands: list[Path] = []
    if os.environ.get("JAVA_HOME"):
        cands.append(Path(os.environ["JAVA_HOME"]))
    cands += sorted((Path.home() / ".local/jdk").glob("jdk-*"), reverse=True)
    cands += sorted(Path("/usr/lib/jvm").glob("*"), reverse=True)
    for base in (os.environ.get("ProgramFiles"), os.environ.get("ProgramFiles(x86)"), os.environ.get("LOCALAPPDATA")):
        if base:
            cands += sorted(Path(base).glob("Eclipse Adoptium/jdk-*"), reverse=True)
            cands += sorted(Path(base).glob("Java/jdk-*"), reverse=True)
    for c in cands:
        if any((c / "bin" / e).is_file() for e in ("javac", "javac.exe")) and \
           any((c / "bin" / e).is_file() for e in ("java", "java.exe")):
            return c
    return None


def ensure_jdk() -> Path:
    home = find_java_home()
    if home:
        JOB.say(f"JDK: {home}")
        return home
    import platform
    import tarfile
    import urllib.request
    import zipfile as _zip

    dest = Path.home() / ".local" / "jdk"
    dest.mkdir(parents=True, exist_ok=True)
    os_name = {"nt": "windows", "darwin": "mac"}.get(os.name, "linux")
    arch = "aarch64" if platform.machine().lower() in ("arm64", "aarch64") else "x64"
    url = f"https://api.adoptium.net/v3/binary/latest/{JAVA_MAJOR}/ga/{os_name}/{arch}/jdk/hotspot/normal/eclipse"
    JOB.say(f"No JDK {JAVA_MAJOR} found: downloading Eclipse Temurin {JAVA_MAJOR} "
            f"({os_name}/{arch}, about 140 MB) to {dest} ...")
    archive = dest / "jdk.download"
    urllib.request.urlretrieve(url, archive)
    if _zip.is_zipfile(archive):  # the Windows build ships as a .zip
        with _zip.ZipFile(archive) as z:
            z.extractall(dest)
    else:
        with tarfile.open(archive) as tar:
            try:
                tar.extractall(dest, filter="data")
            except TypeError:  # Python < 3.12 has no `filter=`
                tar.extractall(dest)
    archive.unlink(missing_ok=True)
    home = find_java_home()
    if not home:
        raise RuntimeError("The downloaded JDK has no javac.")
    return home


def ensure_prepare_binary() -> Path:
    for rel in ("target/release/horizon-prepare", "horizon-prepare"):
        exe = PROJECT / rel
        if exe.is_file() and os.access(exe, os.X_OK):
            return exe
    import subprocess

    cargo = shutil.which("cargo") or str(Path.home() / ".cargo/bin/cargo")
    if not Path(cargo).exists():
        raise RuntimeError("horizon-prepare is not built and cargo was not found (install Rust: https://rustup.rs).")
    JOB.say("Building horizon-prepare (cargo build --release -p horizon-prepare) ...")
    subprocess.run([cargo, "build", "--release", "-p", "horizon-prepare"], cwd=PROJECT, check=True)
    return PROJECT / "target/release/horizon-prepare"


def run_prepare(install: dict) -> None:
    """horizon-prepare on the chosen install, straight into xbox-assets/resources/."""
    import subprocess

    exe = ensure_prepare_binary()
    java = ensure_jdk()
    env = dict(os.environ, JAVA_HOME=str(java), PATH=f"{java / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}")
    OUT.mkdir(parents=True, exist_ok=True)
    flag = "--prism-dir" if install["kind"] == "prism" else "--minecraft-dir"
    cmd = [str(exe), "--prepare", "--complete", flag, install["path"], "--root", str(PROJECT),
           "--output", str(OUT), "--progress", "json"]
    JOB.say(f"{install['label']}: {install['path']}")
    JOB.say("Preparing (about 2 minutes, Java runs Mojang's data generators) ...")
    proc = subprocess.Popen(cmd, cwd=PROJECT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    failed = None
    assert proc.stdout
    for line in proc.stdout:
        line = line.strip()
        try:
            msg = json.loads(line)
        except ValueError:
            if line:
                JOB.say(line)
            continue
        if "message" in msg:
            JOB.say(msg["message"])
        if "fraction" in msg:
            with JOB.lock:
                JOB.fraction = 0.9 * float(msg["fraction"])
        if "error" in msg:
            failed = msg["error"]
            JOB.say("Error: " + failed)
    code = proc.wait()
    if code != 0 or failed:
        raise RuntimeError(failed or f"horizon-prepare exited with {code}")
    if not (OUT / "horizon-resources.json").is_file():
        raise RuntimeError("horizon-prepare finished but horizon-resources.json is missing.")
    files = sum(1 for p in OUT.rglob("*") if p.is_file())
    JOB.say(f"Ready: {files} files in {OUT}")


def repo_slug() -> str:
    import re
    import subprocess

    url = subprocess.run(["git", "remote", "get-url", "origin"], cwd=PROJECT, capture_output=True, text=True).stdout.strip()
    m = re.search(r"github\.com[:/]+([^/]+/[^/]+?)(?:\.git)?/?$", url)
    if not m:
        raise RuntimeError(f"origin is not a GitHub repository: {url!r}")
    return m.group(1)


def upload_resources() -> None:
    """Zip xbox-assets/resources and attach it to the private repo's release; the CI packs it in the .msix."""
    import subprocess

    gh = shutil.which("gh")
    if not gh:
        raise RuntimeError("--upload needs the GitHub CLI (gh) and `gh auth login`.")
    repo = repo_slug()
    private = subprocess.run([gh, "repo", "view", repo, "--json", "isPrivate", "-q", ".isPrivate"],
                             capture_output=True, text=True).stdout.strip()
    if private != "true":
        raise RuntimeError(f"{repo} is not a private repository: Mojang's files are never uploaded there.")
    if not (OUT / "horizon-resources.json").is_file():
        raise RuntimeError("Nothing to upload: run the preparation first.")
    zip_path = PROJECT / "xbox-assets" / RELEASE_ASSET
    JOB.say(f"Zipping {OUT} ...")
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as z:
        for f in sorted(OUT.rglob("*")):
            if f.is_file() and f.suffix != ".log":
                z.write(f, f.relative_to(OUT).as_posix())
    JOB.say(f"{zip_path.stat().st_size / 1e6:.0f} MB; uploading to {repo} release {RELEASE_TAG} ...")
    if subprocess.run([gh, "release", "view", RELEASE_TAG, "-R", repo], capture_output=True).returncode != 0:
        subprocess.run([gh, "release", "create", RELEASE_TAG, "-R", repo, "--prerelease",
                        "--title", "Xbox resources (private)",
                        "--notes", "Your own prepared Minecraft resources for the Xbox build. Private; never publish."],
                       check=True)
    subprocess.run([gh, "release", "upload", RELEASE_TAG, str(zip_path), "-R", repo, "--clobber"], check=True)
    JOB.say("Uploaded. The next GitHub build packs these resources into the .msix "
            "(push anything, or: gh workflow run build).")


def run_auto_job(install: dict, upload: bool) -> None:
    try:
        run_prepare(install)
        if upload:
            upload_resources()
        with JOB.lock:
            JOB.fraction = 1.0
            JOB.state = "done"
        if upload:
            JOB.say("Done. The next GitHub build packs these resources into the .msix.")
        else:
            JOB.say("Done. Your game files are in xbox-assets/resources/.")
            JOB.say("Next: put that folder on the console (see the README, 'Put the game files on the "
                    "console'), or run the GitHub build for one .msix that already has them inside.")
    except Exception as exc:
        JOB.say(f"Error: {exc}")
        with JOB.lock:
            JOB.state = "error"



PAGE = """<!doctype html><html lang="en"><meta charset="utf-8"><title>Horizon Xbox asset tool</title>
<style>
body{font:16px system-ui,sans-serif;background:#18181b;color:#e4e4e7;max-width:760px;margin:2rem auto;padding:0 1rem}
#drop{border:3px dashed #52525b;border-radius:14px;padding:3rem 1rem;text-align:center;cursor:pointer}
#drop.over{border-color:#4ade80;background:#1f2a22}
label{display:block;margin:.5rem 0}input[type=text]{width:100%;padding:.4rem;background:#27272a;color:inherit;border:1px solid #52525b;border-radius:6px}
progress{width:100%;height:1.2rem;margin-top:1rem}pre{background:#09090b;padding:1rem;border-radius:8px;max-height:20rem;overflow:auto;white-space:pre-wrap}
small{color:#a1a1aa}
</style>
<h1>Horizon Xbox: prepare your resources</h1>
<h2>Found on this computer</h2>
<div id="found">searching ...</div>
<label><input type="checkbox" id="up"> Also upload to my private GitHub repo (the build then packs it into the .msix)</label>
<button id="start" disabled>Start</button>
<details><summary>Nothing found? Drop a client jar instead (textures and sounds only)</summary>
<p>Drop <b>your own</b> Minecraft Java client jar (e.g. <code>~/.minecraft/versions/26.3/26.3.jar</code>)
here. Everything is extracted on this computer into <code>xbox-assets/resources/assets/</code>
(ignored by git). Nothing is uploaded anywhere.</p>
<label><input type="checkbox" id="all" checked> Also models, block states, languages, fonts (not only textures)</label>
<label><input type="checkbox" id="snd" checked> Also sounds (from the official launcher's asset store)</label>
<label>Minecraft folder for the sounds <small>(empty = look in ~/.minecraft, Flatpak, Prism)</small>
<input type="text" id="mc" placeholder="/home/you/.minecraft"></label>
<div id="drop">Drop the .jar here, or click to choose it<input id="file" type="file" accept=".jar,.zip" hidden></div>
</details>
<progress id="bar" value="0" max="1"></progress><pre id="log"></pre>
<script>
const drop=document.getElementById('drop'),file=document.getElementById('file'),log=document.getElementById('log'),bar=document.getElementById('bar');
let installs=[];
(async()=>{installs=await (await fetch('/detect')).json();const f=document.getElementById('found');
 if(!installs.length){f.textContent='No install with the pinned Minecraft version found. Start it once in your launcher, or use the jar drop below.';return}
 f.innerHTML=installs.map((i,n)=>`<label><input type="radio" name="inst" value="${n}" ${n?'':'checked'}> ${i.label} - ${i.version} <small>${i.path}${i.sounds?'':' (no sound store)'}</small></label>`).join('');
 document.getElementById('start').disabled=false})();
document.getElementById('start').onclick=async()=>{const n=document.querySelector('input[name=inst]:checked').value;
 const q=new URLSearchParams({n,upload:+document.getElementById('up').checked});
 const r=await fetch('/start?'+q,{method:'POST'});if(!r.ok){log.textContent=await r.text();return}poll()};
drop.onclick=()=>file.click();
file.onchange=()=>file.files[0]&&send(file.files[0]);
['dragenter','dragover'].forEach(e=>drop.addEventListener(e,ev=>{ev.preventDefault();drop.classList.add('over')}));
['dragleave','drop'].forEach(e=>drop.addEventListener(e,ev=>{ev.preventDefault();drop.classList.remove('over')}));
drop.addEventListener('drop',ev=>{const f=ev.dataTransfer.files[0];f&&send(f)});
async function send(f){
  log.textContent='Sending '+f.name+' ...\\n';
  const q=new URLSearchParams({name:f.name,all:+document.getElementById('all').checked,
    sounds:+document.getElementById('snd').checked,mc:document.getElementById('mc').value});
  const r=await fetch('/upload?'+q,{method:'POST',body:f});
  if(!r.ok){log.textContent+=await r.text();return}
  poll();
}
async function poll(){
  const s=await (await fetch('/status')).json();
  log.textContent=s.log.join('\\n');log.scrollTop=log.scrollHeight;bar.value=s.fraction;
  if(s.state==='running')setTimeout(poll,500);
}
</script></html>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args) -> None:  # quiet
        pass

    def _send(self, code: int, body: bytes, ctype: str = "text/plain; charset=utf-8") -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _local_only(self) -> bool:
        # A web page on another site must not be able to drive this tool (DNS rebinding / CSRF).
        host = (self.headers.get("Host") or "").split(":")[0]
        origin = self.headers.get("Origin")
        if host not in ("127.0.0.1", "localhost"):
            return False
        return origin is None or urlparse(origin).hostname in ("127.0.0.1", "localhost")

    def do_GET(self) -> None:
        if not self._local_only():
            return self._send(403, b"forbidden")
        path = urlparse(self.path).path
        if path == "/":
            self._send(200, PAGE.encode(), "text/html; charset=utf-8")
        elif path == "/detect":
            self._send(200, json.dumps(detect_installs()).encode(), "application/json")
        elif path == "/status":
            self._send(200, json.dumps(JOB.snapshot()).encode(), "application/json")
        else:
            self._send(404, b"not found")

    def do_POST(self) -> None:
        if not self._local_only():
            return self._send(403, b"forbidden")
        url = urlparse(self.path)
        if url.path == "/start":
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            installs = detect_installs()
            try:
                install = installs[int(q.get("n", "0"))]
            except (ValueError, IndexError):
                return self._send(400, b"unknown install")
            with JOB.lock:
                if JOB.state == "running":
                    return self._send(409, b"A job is running already.")
                JOB.state, JOB.log, JOB.fraction = "running", [], 0.0
            threading.Thread(target=run_auto_job, args=(install, q.get("upload") == "1"), daemon=True).start()
            return self._send(202, b"started")
        if url.path != "/upload":
            return self._send(404, b"not found")
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        length = int(self.headers.get("Content-Length") or 0)
        if not 0 < length <= MAX_UPLOAD:
            return self._send(400, b"empty or too large upload")
        with JOB.lock:
            if JOB.state == "running":
                return self._send(409, b"A job is running already.")
            JOB.state = "running"
            JOB.log = []
            JOB.fraction = 0.0
        tmp = Path(tempfile.mkstemp(suffix=".jar", prefix="horizon-xbox-")[1])
        try:
            with open(tmp, "wb") as out:
                remaining = length
                while remaining:
                    chunk = self.rfile.read(min(1 << 20, remaining))
                    if not chunk:
                        break
                    out.write(chunk)
                    remaining -= len(chunk)
            if remaining or not zipfile.is_zipfile(tmp):
                raise ValueError("That is not a complete jar/zip file.")
        except Exception as exc:
            tmp.unlink(missing_ok=True)
            with JOB.lock:
                JOB.state = "error"
            return self._send(400, f"Upload failed: {exc}".encode())
        threading.Thread(
            target=run_job,
            args=(tmp, q.get("all") == "1", q.get("sounds") == "1", q.get("mc") or ARGS.minecraft_dir),
            daemon=True,
        ).start()
        self._send(202, b"started")


def main() -> None:
    global ARGS
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--no-browser", action="store_true")
    ap.add_argument("--minecraft-dir", help="folder with assets/indexes and assets/objects")
    ap.add_argument("--auto", action="store_true", help="no page: find the install, prepare, (upload), exit")
    ap.add_argument("--upload", action="store_true", help="with --auto: attach the result to the private repo's release")
    ARGS = ap.parse_args()
    if ARGS.auto:
        installs = detect_installs()
        if not installs:
            raise SystemExit(f"No Minecraft {pinned_version()} found in the usual launcher folders. "
                             "Start that version once in Prism or the official launcher.")
        JOB.state = "running"
        run_auto_job(installs[0], ARGS.upload)
        raise SystemExit(0 if JOB.state == "done" else 1)
    server = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    url = f"http://127.0.0.1:{ARGS.port}/"
    print(f"Horizon Xbox asset tool: {url}  (Ctrl+C to stop)\nOutput folder: {OUT}")
    if not ARGS.no_browser:
        threading.Timer(0.5, lambda: webbrowser.open(url)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
