#!/usr/bin/env python3
"""Writes App/MacAppStore/Connector-Licences.txt: the licences of Cloudflare's connector and of everything built into it.
   python3 -I tools/connector-licences.py   (after tools/get-connector.sh)"""
import concurrent.futures, io, pathlib, re, subprocess, sys, zipfile
root = pathlib.Path(__file__).resolve().parent.parent / "App/MacAppStore"
version = (root / "vendor/version").read_text().strip()
raw = (root / "vendor/cloudflared").read_bytes()
mods = []
# the list of what it was built from is inside the program: "dep\t<module>\t<version>\t<sum>", then "=>\t…" where one was replaced
for m in re.finditer(rb"\n(dep|=>)\t([A-Za-z0-9./_~-]+)\t(v[^\t\n]+)", raw):
    e = (m[2].decode(), m[3].decode())
    if m[1] == b"=>": mods[-1] = e
    elif e not in mods: mods.append(e)
def get(url): return subprocess.run(["curl", "-fsSL", "--retry", "3", url], capture_output=True, check=True).stdout
esc = lambda s: re.sub("[A-Z]", lambda c: "!" + c[0].lower(), s)
def one(e):
    z = zipfile.ZipFile(io.BytesIO(get(f"https://proxy.golang.org/{esc(e[0])}/@v/{esc(e[1])}.zip")))
    top = f"{e[0]}@{e[1]}/"
    names = [n for n in z.namelist() if n.startswith(top) and re.fullmatch(r"(LICEN[SC]E|NOTICE|COPYING|PATENTS)[^/]*", n[len(top):], re.I)]
    return e, [z.read(n).decode("utf-8", "replace").strip() for n in sorted(names)]
own = get(f"https://raw.githubusercontent.com/cloudflare/cloudflared/{version}/LICENSE").decode().strip()
go = get("https://raw.githubusercontent.com/golang/go/master/LICENSE").decode().strip()
out = ["Camdwell contains cloudflared, Cloudflare's connector, which it runs only when Remote Access uses Cloudflare.\n"
       f"Version {version}, unchanged but for its signature. Source: https://github.com/cloudflare/cloudflared\n"
       "Its licence, and those of the software built into it, follow.", f"cloudflared {version}\n\n{own}", f"The Go programming language\n\n{go}"]
missing = []
with concurrent.futures.ThreadPoolExecutor(12) as p:
    for e, texts in p.map(one, mods):
        if not texts: missing.append(e)
        out.append(f"{e[0]} {e[1]}\n\n" + "\n\n".join(texts))
(root / "Connector-Licences.txt").write_text(("\n\n" + "=" * 80 + "\n\n").join(out) + "\n")
print(len(mods), "modules; without a licence file:", missing or "none")
sys.exit(bool(missing))
