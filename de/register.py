#!/usr/bin/env python3
"""Create the MESA Paseo DE tools and apps through the Terrain API.

    VICE_INTEGRATOR_USERNAME=... VICE_INTEGRATOR_PASSWORD=... \\
        python3 de/register.py --admin [--variant sandbox] [--dry-run]

Run this yourself, from a shell that has the credentials in its environment
(never argv, never a file in this repo). The images must already be in Harbor
under the pinned tags the tool specs name (`make de-specs` writes them).

  --variant sandbox      tool mesa-paseo-sandbox      -> app "MESA Paseo Sandbox"        (default; needs --admin)
  --variant gpu-sandbox  tool mesa-paseo-gpu-sandbox  -> app "MESA Paseo Sandbox (GPU)"  (needs --admin)
  --variant cpu          tool mesa-paseo              -> app "MESA Paseo"                (needs --admin)
  --variant gpu          tool mesa-paseo-gpu          -> app "MESA Paseo (GPU)"          (needs --admin)
  --all                  the four of them

Every Paseo session is driven by agents, so the Sandbox pair (no sudo) is the
one to register and try first; the other pair keeps passwordless sudo.

GPU requests, the /dev/shm device and memory above 16 GiB need Terrain's
/admin/tools API: pass --admin as a DE admin, with DE_IMPLEMENTOR_EMAIL set
(DE_IMPLEMENTOR defaults to "CyVerse MESA"). The script refuses to create such
a tool through the user API, where those fields would be dropped while the
tool's name and version, which are unique across the DE, would be taken.

Idempotent: an existing tool with the same name+version is reused, not
duplicated. An app with the same name (the public one, else a private one you
own) is reused too, but only if its latest version runs this variant's tool on
the mesa-paseo image (anyone can publish an app under the same name); when it
has no version labelled with the tool version, the
script adds one on the new tool (POST /apps/de/<id>/versions), so the app keeps
its id, its older versions stay, and new launches use the new one. That is how
a new image revision (`make de-specs`, e.g. 0.20.2-r2) reaches the DE apps.
New apps are created private; publish them in the DE (Apps > ... > Make Public)
once they have been tried. Adding a version to a public app may need a DE admin
account. The "<name> (GPU)" app names are what the MESA Portal's
link_app_variants pairs on one card.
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
        "description": _COMMON + " Up to 4 NVIDIA GPUs (choose 1-4 when you launch) with Ollama for local models (run ollama-setup). AI Sandbox "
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
        "description": _COMMON + " Up to 4 NVIDIA GPUs (choose 1-4 when you launch) with Ollama for local models (run ollama-setup). This image "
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


def find_app(t, name):
    """The DE app named ``name`` that this script manages: the public one if
    there is exactly one, else the private one you own; None when neither
    exists. Exits when the name is ambiguous, so no version lands on the wrong app."""
    found = t.call("GET", "/apps", query={"search": name, "limit": 100})
    same = [a for a in found.get("apps", []) if a.get("name") == name and a.get("system_id", "de") == "de"]
    public = [a for a in same if a.get("is_public")]
    if len(public) > 1:
        sys.exit(f"{len(public)} public apps are named {name!r} ({', '.join(a['id'] for a in public)}); "
                 "add the version in the DE by hand")
    if public:
        return public[0]
    own = [a for a in same if a.get("permission") == "own"]
    if len(own) > 1:
        sys.exit(f"you own {len(own)} private apps named {name!r} ({', '.join(a['id'] for a in own)}); "
                 "delete the extra ones in the DE first")
    return own[0] if own else None


def app_version_labels(details, app):
    labels = {app.get("version"), details.get("version")}
    labels.update(v.get("version") for v in details.get("versions") or [] if isinstance(v, dict))
    labels.discard(None)
    return labels


def verify_app_is_ours(t, app, details, tool):
    """Anyone can publish an app under the same name. Before a version is added
    (with a DE admin token, which could write to any app), the app's latest
    version must run a tool of this variant's name on this repo's image."""
    want_name = tool["name"]
    want_image = tool["container"]["image"]["name"]
    ok = []
    for entry in details.get("tools") or []:
        if not isinstance(entry, dict) or not entry.get("id"):
            continue
        got = t.call("GET", f"/tools/{entry['id']}")
        image = ((got.get("container") or {}).get("image") or {}).get("name")
        if got.get("name") == want_name and image == want_image:
            ok.append(entry["id"])
    if not ok:
        sys.exit(f"app {app['id']} is named {app.get('name')!r} but its latest version runs no tool "
                 f"{want_name} on {want_image}: not touching it. Add the version in the DE by hand if it is ours.")


def ensure_app(t, variant, tool, dry):
    """Find the app or create it private; when it exists without a version
    labelled with this tool version (a new image revision), add that version."""
    cfg = APPS[variant]
    label = tool["version"]
    body = {
        "name": cfg["name"],
        "description": cfg["description"],
        "version": label,
        "tools": [{
            "id": tool["id"], "name": tool["name"], "version": tool["version"],
            "type": "interactive", "interactive": True, "restricted": False,
        }],
        "references": REFERENCES,
        "groups": [],
    }
    app = find_app(t, cfg["name"])
    if app is None:
        if dry:
            print(f"[dry-run] would POST /apps/de {json.dumps(body, indent=1)[:600]}")
            return body
        app = t.call("POST", "/apps/de", body)
        print(f"app created: {cfg['name']} {label} ({app['id']})  https://de.cyverse.org/apps/de/{app['id']}")
        return app

    where = "public" if app.get("is_public") else "private"
    details = t.call("GET", f"/apps/de/{app['id']}/details")
    verify_app_is_ours(t, app, details, tool)
    labels = app_version_labels(details, app)
    shown = ", ".join(sorted(labels)) or "none reported"
    current = [x.get("name", "?") + " " + str(x.get("version", "?")) for x in details.get("tools") or []]
    print(f"app exists ({where}): {cfg['name']} ({app['id']}); versions: {shown}; "
          f"latest version runs: {', '.join(current) or '?'}")
    if label in labels:
        print(f"  version {label} present, nothing to add")
        return app
    # The Paseo apps take no parameters. A version is sent with its own groups
    # (the DE copies only the documentation), so refuse rather than silently
    # drop parameters that someone added in the DE app editor.
    ui = t.call("GET", f"/apps/de/{app['id']}/ui")
    params = [p.get("label") or p.get("name") or p.get("id")
              for g in ui.get("groups") or [] for p in g.get("parameters") or []]
    if params:
        sys.exit(f"{cfg['name']} has parameters ({', '.join(map(str, params))}), which this script would "
                 f"drop: add version {label} in the DE app editor (Create Version) instead")
    body["description"] = details.get("description") or cfg["description"]
    if dry:
        print(f"[dry-run] would POST /apps/de/{app['id']}/versions  version {label} on tool "
              f"{tool['name']} {tool['version']}")
        return app
    t.call("POST", f"/apps/de/{app['id']}/versions", body)
    after = app_version_labels(t.call("GET", f"/apps/de/{app['id']}/details"), {})
    if label not in after:
        sys.exit(f"POST /apps/de/{app['id']}/versions returned, but the app lists no version {label} "
                 f"(versions: {', '.join(sorted(after)) or 'none'})")
    print(f"  app version added: {cfg['name']} {label} on tool {tool['name']} {tool['version']}")
    return app


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--variant", action="append", choices=ORDER, default=[],
                    help="variant to register; repeatable (default: sandbox)")
    ap.add_argument("--all", action="store_true", help="all four variants")
    ap.add_argument("--admin", action="store_true",
                    help="create/fix tools through /admin/tools (DE admins; required for all four variants)")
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
