import json, base64, subprocess, urllib.request, sys

tok = subprocess.check_output(["gh", "auth", "token"]).decode().strip()
repo = "LEVI13213/minecraft-for-xbox"
dst = sys.argv[1]
src = "/home/levi/Downloads/horizon-xbox/" + dst
msg = sys.argv[2] if len(sys.argv) > 2 else "update " + dst

def api(method, url, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, method=method, data=data,
                                 headers={"Authorization": "token " + tok,
                                          "Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=120))

meta = api("GET", "https://api.github.com/repos/%s/contents/%s?ref=main" % (repo, dst))
content = base64.b64encode(open(src, "rb").read()).decode()
r = api("PUT", "https://api.github.com/repos/%s/contents/%s" % (repo, dst),
        {"message": msg, "content": content, "sha": meta["sha"], "branch": "main"})
print("pushed", dst, "->", r["commit"]["sha"][:12])
