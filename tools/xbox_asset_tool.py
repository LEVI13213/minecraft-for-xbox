#!/usr/bin/env python3
"""Local asset tool for the Horizon Xbox port (Fedora / any Linux, Python 3 standard library only).

Starts a web page on http://127.0.0.1:8765 (this machine only). Drag YOUR OWN Minecraft Java
client jar onto it; the tool extracts, locally and nothing leaves your computer:

  * the textures (and, optionally, the rest of the jar's assets/: models, block states,
    language files, fonts, shaders) from the jar,
  * the sounds (sounds.json and sounds/**) from the official launcher's asset store
    (~/.minecraft/assets, a Flatpak or Prism install), because Mojang does not keep sounds in
    the jar but in the asset index's hashed objects,

into the fixed folder  <project>/xbox-assets/resources/assets/  . That folder is in .gitignore:
Mojang's files never get committed (tools/check_public_tree.py would refuse them anyway).

Layout written (the layout Horizon's `horizon-prepare` uses, so the game reads it as is):
    xbox-assets/resources/assets/minecraft/textures/...
    xbox-assets/resources/assets/minecraft/sounds.json
    xbox-assets/resources/assets/minecraft/sounds/...

NOTE: this tool does NOT create horizon-resources.json and the other generated data files
(block registry, tags, ...): those come from running Mojang's code through
`horizon-prepare` (needs Java). See README.md, "Resources".

Usage:  python3 tools/xbox_asset_tool.py [--port 8765] [--no-browser] [--minecraft-dir DIR]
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
    found = [Path(env)] if env else []
    found += [
        home / ".minecraft",
        home / ".var/app/com.mojang.Minecraft/.minecraft",  # Flatpak launcher
        home / ".local/share/PrismLauncher",
        home / ".var/app/org.prismlauncher.PrismLauncher/data/PrismLauncher",
        home / ".local/share/multimc",
    ]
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


PAGE = """<!doctype html><html lang="en"><meta charset="utf-8"><title>Horizon Xbox asset tool</title>
<style>
body{font:16px system-ui,sans-serif;background:#18181b;color:#e4e4e7;max-width:760px;margin:2rem auto;padding:0 1rem}
#drop{border:3px dashed #52525b;border-radius:14px;padding:3rem 1rem;text-align:center;cursor:pointer}
#drop.over{border-color:#4ade80;background:#1f2a22}
label{display:block;margin:.5rem 0}input[type=text]{width:100%;padding:.4rem;background:#27272a;color:inherit;border:1px solid #52525b;border-radius:6px}
progress{width:100%;height:1.2rem;margin-top:1rem}pre{background:#09090b;padding:1rem;border-radius:8px;max-height:20rem;overflow:auto;white-space:pre-wrap}
small{color:#a1a1aa}
</style>
<h1>Horizon Xbox: extract your assets</h1>
<p>Drop <b>your own</b> Minecraft Java client jar (e.g. <code>~/.minecraft/versions/26.3/26.3.jar</code>)
here. Everything is extracted on this computer into <code>xbox-assets/resources/assets/</code>
(ignored by git). Nothing is uploaded anywhere.</p>
<label><input type="checkbox" id="all" checked> Also models, block states, languages, fonts (not only textures)</label>
<label><input type="checkbox" id="snd" checked> Also sounds (from the official launcher's asset store)</label>
<label>Minecraft folder for the sounds <small>(empty = look in ~/.minecraft, Flatpak, Prism)</small>
<input type="text" id="mc" placeholder="/home/you/.minecraft"></label>
<div id="drop">Drop the .jar here, or click to choose it<input id="file" type="file" accept=".jar,.zip" hidden></div>
<progress id="bar" value="0" max="1"></progress><pre id="log"></pre>
<script>
const drop=document.getElementById('drop'),file=document.getElementById('file'),log=document.getElementById('log'),bar=document.getElementById('bar');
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
        elif path == "/status":
            self._send(200, json.dumps(JOB.snapshot()).encode(), "application/json")
        else:
            self._send(404, b"not found")

    def do_POST(self) -> None:
        if not self._local_only():
            return self._send(403, b"forbidden")
        url = urlparse(self.path)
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
    ARGS = ap.parse_args()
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
