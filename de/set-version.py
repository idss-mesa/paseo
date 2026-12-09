#!/usr/bin/env python3
"""set-version.py PIN — write the pinned image tag into de/tool-*.json.

    python3 de/set-version.py 0.20.2-r2      (`make de-specs` passes the Makefile's pin)

A DE tool version must name exactly one image content, so the tool `version`
and the image `tag` are always the pinned tag of the variant:

    tool-cpu.json          PIN
    tool-gpu.json          PIN-gpu
    tool-sandbox.json      PIN-sandbox
    tool-gpu-sandbox.json  PIN-gpu-sandbox

The Paseo version inside the descriptions is updated too. Nothing else changes.
"""
import json
import os
import re
import sys

SUFFIX = {"tool-cpu.json": "", "tool-gpu.json": "-gpu", "tool-sandbox.json": "-sandbox",
          "tool-gpu-sandbox.json": "-gpu-sandbox"}


def main():
    if len(sys.argv) != 2 or not re.fullmatch(r"\d+\.\d+\.\d+-r\d+", sys.argv[1]):
        sys.exit("usage: set-version.py <paseo version>-r<revision>, e.g. 0.20.2-r1")
    pin = sys.argv[1]
    paseo_version = pin.rsplit("-r", 1)[0]
    here = os.path.dirname(os.path.abspath(__file__))
    for name, suffix in SUFFIX.items():
        path = os.path.join(here, name)
        with open(path) as handle:
            spec = json.load(handle)
        spec["version"] = spec["container"]["image"]["tag"] = pin + suffix
        spec["description"] = re.sub(r"Paseo \d+\.\d+\.\d+", "Paseo " + paseo_version, spec["description"])
        with open(path, "w") as handle:
            json.dump(spec, handle, indent=2)
            handle.write("\n")
        print("%-22s %s %s" % (name, spec["name"], spec["version"]))


if __name__ == "__main__":
    main()
