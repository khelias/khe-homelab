"""Runs a Blender script the way `blender -b --python scene.py -- <args>` does,
on the bpy package from PyPI: agent-vm has no Blender program and no GPU.
Installed as /usr/local/bin/blender by scripts/setup-agent-vm.sh."""

import os
import runpy
import sys
import tempfile

# Blender writes its settings and caches there, and the sandbox keeps ~/.config closed.
os.environ.setdefault("BLENDER_USER_RESOURCES", os.path.join(tempfile.gettempdir(), "blender"))

import bpy  # noqa: E402  (before the script: bmesh and mathutils exist only after it)


def main(argv: list[str]) -> None:
    own = argv[: argv.index("--")] if "--" in argv else argv
    script = None
    words = iter(own)
    for word in words:
        if word in ("-v", "--version"):
            print(f"Blender {bpy.app.version_string} (bpy)")
            return
        if word in ("-P", "--python"):
            script = next(words, None)
        elif word == "--python-exit-code":
            next(words, None)  # a failed script always exits 1 here
        elif word not in ("-b", "--background", "--factory-startup"):
            sys.exit(f"blender: agent-vm's runner does not take {word}")
    if script is None:
        sys.exit("usage: blender -b --python <script.py> [-- <args>]")
    bpy.ops.wm.read_factory_settings()
    sys.argv = ["blender", *argv]
    sys.path.insert(0, os.path.dirname(os.path.abspath(script)))
    runpy.run_path(script, run_name="__main__")


main(sys.argv[1:])
