#!/usr/bin/env python3
"""Create the MESA Paseo DE tools and apps through the Terrain API.

    VICE_INTEGRATOR_USERNAME=... VICE_INTEGRATOR_PASSWORD=... \\
        python3 de/register.py [--variant sandbox] [--dry-run]

Run this yourself, from a shell that has the credentials in its environment
(never argv, never a file in this repo). The images must already be in Harbor
under the pinned tags the tool specs name (`make de-specs` writes them).

  --variant sandbox      tool mesa-paseo-sandbox      -> app "MESA Paseo Sandbox"        (default)
  --variant gpu-sandbox  tool mesa-paseo-gpu-sandbox  -> app "MESA Paseo Sandbox (GPU)"  (needs --admin)
  --variant cpu          tool mesa-paseo              -> app "MESA Paseo"
  --variant gpu          tool mesa-paseo-gpu          -> app "MESA Paseo (GPU)"          (needs --admin)
  --all                  the four of them

Every Paseo session is driven by agents, so the Sandbox pair (no sudo) is the
one to register and try first; the other pair keeps passwordless sudo.

GPU requests, the /dev/shm device and memory above 16 GiB need Terrain's
/admin/tools API: pass --admin as a DE admin, with DE_IMPLEMENTOR_EMAIL set
(DE_IMPLEMENTOR defaults to "CyVerse MESA"). The script refuses to create such
a tool through the user API, where those fields would be dropped while the
tool's name and version, which are unique across the DE, would be taken.

Idempotent: an existing tool with the same name+version, or an app with the
same name owned by you, is reused, not duplicated. Apps are created private;
publish them in the DE (Apps > ... > Make Public) once they have been tried.
A new image revision is a new tool version: add it to the existing app in the
DE ("New version"), this script does not do that. The "<name> (GPU)" app names
are what the MESA Portal's link_app_variants pairs on one card.
"""
import argparse
import base64
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("TERRAIN_URL", "https://de.cyverse.org/terrain")
HERE = os.path.dirname(os.path.abspath(__file__))

REFERENCES = [
    "https://github.com/getpaseo/paseo",
    "https://paseo.sh/docs",
    "https://github.com/idss-mesa/paseo",
]

_COMMON = (
    "Run several AI coding agents side by side in the browser with Paseo: Claude Code, Codex, OpenCode and "
    "Goose, each with its own terminal, git worktree and schedule. Open a terminal and run aiverde-setup "
    "once to use CyVerse AI VERDE models. The MESA MCP servers (Data Store, mesa-mcp, DuckLake, Formation) "
    "and the Data Store tools (gocmd, cyverse-login, duckdb) are pre-configured. Keep results in the Data "
    "Store; the home directory is discarded when the analysis ends."
)

APPS = {
    "sandbox": {
        "tool_file": "tool-sandbox.json",
        "name": "MESA Paseo Sandbox",
        "description": _COMMON + " AI Sandbox image: no sudo and no way to become root, for agent-driven sessions.",
    },
    "gpu-sandbox": {
        "tool_file": "tool-gpu-sandbox.json",
        "name": "MESA Paseo Sandbox (GPU)",
        "description": _COMMON + " One NVIDIA GPU with Ollama for local models (run ollama-setup). AI Sandbox "
        "image: no sudo and no way to become root, for agent-driven sessions.",
    },
    "cpu": {
        "tool_file": "tool-cpu.json",
        "name": "MESA Paseo",
        "description": _COMMON + " This image keeps passwordless sudo, and so do the agents you start in it; "
        "use MESA Paseo Sandbox unless you need to change the environment.",
    },
    "gpu": {
        "tool_file": "tool-gpu.json",
        "name": "MESA Paseo (GPU)",
        "description": _COMMON + " One NVIDIA GPU with Ollama for local models (run ollama-setup). This image "
        "keeps passwordless sudo, and so do the agents you start in it; use MESA Paseo Sandbox (GPU) unless "
        "you need to change the environment.",
    },
}
ORDER = ["sandbox", "gpu-sandbox", "cpu", "gpu"]
USER_API_MEMORY_LIMIT = 17179869184  # 16 GiB: the most the user tools API accepts


class Terrain:
    def __init__(self, user, password):
        req = urllib.request.Request(BASE + "/token/keycloak")
        cred = base64.b64encode(f"{user}:{password}".encode()).decode()
        req.add_header("Authorization", "Basic " + cred)
        with urllib.request.urlopen(req, timeout=60) as r:
            self.token = json.load(r)["access_token"]

    def call(self, method, path, body=None, query=None):
        url = BASE + path + ("?" + urllib.parse.urlencode(query) if query else "")
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + self.token)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            sys.exit(f"{method} {path} -> HTTP {e.code}: {e.read().decode(errors='replace')[:2000]}")


GPU_KEYS = ("min_gpus", "max_gpus", "gpu_models")


def needs_admin(spec):
    """True when the user tools API would reject or silently drop part of the spec."""
    container = spec["container"]
    return (any(key in container for key in GPU_KEYS) or "container_devices" in container
            or container.get("memory_limit", 0) > USER_API_MEMORY_LIMIT)


def dropped_fields(spec, got):
    """container fields of spec that Terrain did not store as requested"""
    bad = []
    for k, v in spec["container"].items():
        if k not in got or (not isinstance(v, (dict, list)) and got[k] != v):
            bad.append((k, v, got.get(k)))
    return bad


def admin_spec(spec):
    """/admin/tools requires an implementation block (implementor, contact
    email, test files). The email comes from the environment, so no address is
    committed with the tool specs."""
    email = os.environ.get("DE_IMPLEMENTOR_EMAIL", "").strip()
    if "@" not in email:
        sys.exit("--admin: set DE_IMPLEMENTOR_EMAIL (the contact address shown on the DE tool)")
    return {**spec, "implementation": {
        "implementor": os.environ.get("DE_IMPLEMENTOR", "CyVerse MESA"),
        "implementor_email": email,
        "test": {"input_files": [], "output_files": []},
    }}


def ensure_tool(t, spec, dry, admin):
    """Find or create the tool. GPU tools go through /admin/tools: the user
    tools API rejects or drops GPU requests, /dev/shm devices and memory over
    16 GiB. A tool that exists but lost those fields is fixed in place (admin)."""
    gpu = any(k in spec["container"] for k in GPU_KEYS)
    tool = None
    found = t.call("GET", "/tools", query={"search": spec["name"], "limit": 100})
    for cand in found.get("tools", []):
        if cand.get("name") == spec["name"] and cand.get("version") == spec["version"]:
            tool = cand
            print(f"tool exists: {spec['name']} {spec['version']} ({tool['id']})")
            break
    if tool is None:
        if dry:
            if admin:
                admin_spec(spec)  # fail the dry run too if the email is missing
            print(f"[dry-run] would POST {'/admin/tools' if admin else '/tools'} {spec['name']} {spec['version']}")
            return {"id": "DRY-RUN", **spec}
        if admin:
            res = t.call("POST", "/admin/tools", {"tools": [admin_spec(spec)]})
            ids = res.get("tool_ids") or ([res["id"]] if "id" in res else [])
            if not ids:
                sys.exit(f"POST /admin/tools returned no tool id: {res}")
            tool = {"id": ids[0], **spec}
        else:
            tool = t.call("POST", "/tools", spec)
        print(f"tool created: {spec['name']} {spec['version']} ({tool['id']})")
    if dry:
        return tool
    got = t.call("GET", f"/tools/{tool['id']}").get("container", {})
    bad = dropped_fields(spec, got)
    if bad and admin:
        print(f"  fixing {len(bad)} container field(s) through PATCH /admin/tools/{tool['id']}")
        t.call("PATCH", f"/admin/tools/{tool['id']}", {k: v for k, v in spec.items() if k != "interactive"})
        got = t.call("GET", f"/tools/{tool['id']}").get("container", {})
        bad = dropped_fields(spec, got)
    for k, want, have in bad:
        print(f"  WARNING: container.{k} requested {want!r}, Terrain has {have!r}")
    if gpu and not (got.get("max_gpus") or 0) > 0:
        sys.exit(f"tool {tool['id']} has no GPU request (max_gpus={got.get('max_gpus')!r}); "
                 "not creating a CPU-only app under the GPU name. Re-run with --admin as a DE admin.")
    return tool


def ensure_app(t, variant, tool, dry):
    cfg = APPS[variant]
    found = t.call("GET", "/apps", query={"search": cfg["name"], "limit": 100})
    for app in found.get("apps", []):
        if app.get("name") == cfg["name"] and not app.get("is_public") and app.get("permission") == "own":
            print(f"app exists: {cfg['name']} ({app['id']})")
            return app
    body = {
        "name": cfg["name"],
        "description": cfg["description"],
        "version": tool["version"],
        "tools": [{
            "id": tool["id"], "name": tool["name"], "version": tool["version"],
            "type": "interactive", "interactive": True, "restricted": False,
        }],
        "references": REFERENCES,
        "groups": [],
    }
    if dry:
        print(f"[dry-run] would POST /apps/de {json.dumps(body, indent=1)[:600]}")
        return body
    app = t.call("POST", "/apps/de", body)
    print(f"app created: {cfg['name']} ({app['id']})  https://de.cyverse.org/apps/de/{app['id']}")
    return app


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--variant", action="append", choices=ORDER, default=[],
                    help="variant to register; repeatable (default: sandbox)")
    ap.add_argument("--all", action="store_true", help="all four variants")
    ap.add_argument("--admin", action="store_true",
                    help="create/fix tools through /admin/tools (DE admins; required for the GPU variants)")
    ap.add_argument("--dry-run", action="store_true", help="look up what exists, create nothing")
    a = ap.parse_args()
    wanted = set(ORDER if a.all else (a.variant or ["sandbox"]))
    variants = [v for v in ORDER if v in wanted]

    # Everything that can be checked without the network is checked first, so a
    # mistake cannot leave a half-registered set behind.
    specs = {}
    for v in variants:
        with open(os.path.join(HERE, APPS[v]["tool_file"])) as f:
            specs[v] = json.load(f)
        if specs[v]["version"] != specs[v]["container"]["image"]["tag"]:
            sys.exit(f"{APPS[v]['tool_file']}: version and image tag differ (run `make de-specs`)")
        if needs_admin(specs[v]) and not a.admin:
            sys.exit(f"variant {v}: {specs[v]['name']} asks for a GPU, /dev/shm or more than 16 GiB, which only "
                     "/admin/tools stores. Re-run with --admin as a DE admin (and DE_IMPLEMENTOR_EMAIL set).")
        if a.admin:
            admin_spec(specs[v])  # exits when DE_IMPLEMENTOR_EMAIL is missing

    user = os.environ.get("VICE_INTEGRATOR_USERNAME")
    pw = os.environ.get("VICE_INTEGRATOR_PASSWORD")
    if not user or not pw:
        sys.exit("set VICE_INTEGRATOR_USERNAME and VICE_INTEGRATOR_PASSWORD in the environment")
    t = Terrain(user, pw)
    for v in variants:
        tool = ensure_tool(t, specs[v], a.dry_run, a.admin)
        ensure_app(t, v, tool, a.dry_run)


if __name__ == "__main__":
    main()
