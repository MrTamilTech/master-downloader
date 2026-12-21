#!/usr/bin/env python3
# Used by Master Downloader.app ("Send to DaVinci Resolve" and auto-import). Talks to a running
# DaVinci Resolve Studio through its external scripting module.
#
#   send_to_resolve.py status                       -> read-only: version + current project
#   send_to_resolve.py import [--append] FILE...     -> import into bin "Master Downloader"
#
# Prints exactly one JSON line. {"ok": true, ...} or {"ok": false, "code": "...", "error": "..."}.
# Codes: not_installed, not_running, scripting_off, no_project, import_failed, bad_args.

import json
import os
import subprocess
import sys

BIN_NAME = "Master Downloader"
SCRIPT_API = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting"
SCRIPT_LIB = "/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/fusionscript.so"


def out(obj):
    print(json.dumps(obj))
    sys.exit(0 if obj.get("ok") else 1)


def fail(code, error):
    out({"ok": False, "code": code, "error": error})


def resolve_running():
    try:
        r = subprocess.run(["pgrep", "-f", "DaVinci Resolve.app/Contents/MacOS/Resolve"],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return r.returncode == 0
    except Exception:
        return True  # cannot tell; let the connection attempt decide


def connect():
    os.environ.setdefault("RESOLVE_SCRIPT_API", SCRIPT_API)
    os.environ.setdefault("RESOLVE_SCRIPT_LIB", SCRIPT_LIB)
    modules = os.path.join(os.environ["RESOLVE_SCRIPT_API"], "Modules")
    if not os.path.isdir(modules) or not os.path.exists(os.environ["RESOLVE_SCRIPT_LIB"]):
        fail("not_installed", "DaVinci Resolve (Studio) scripting files were not found. Install DaVinci Resolve Studio.")
    sys.path.append(modules)
    try:
        import DaVinciResolveScript as dvr
    except Exception as e:
        fail("not_installed", "Could not load Resolve's scripting module: %s" % e)
    if not resolve_running():
        fail("not_running", "DaVinci Resolve is not running. Open Resolve and a project, then try again.")
    try:
        resolve = dvr.scriptapp("Resolve")
    except Exception:
        resolve = None
    if not resolve:
        fail("scripting_off", "Resolve is running but does not accept external scripts. In Resolve: "
             "Preferences > System > General > External scripting using: Local, then restart Resolve.")
    return resolve


def current_project(resolve):
    pm = resolve.GetProjectManager()
    project = pm.GetCurrentProject() if pm else None
    if not project:
        fail("no_project", "No project is open in Resolve. Open a project first.")
    return project


def do_status():
    resolve = connect()
    pm = resolve.GetProjectManager()
    project = pm.GetCurrentProject() if pm else None
    out({"ok": True, "product": resolve.GetProductName(), "version": resolve.GetVersionString(),
         "project": project.GetName() if project else None})


def do_import(paths, append):
    for p in paths:
        if not os.path.exists(p):
            fail("bad_args", "File not found: %s" % p)
    resolve = connect()
    project = current_project(resolve)
    pool = project.GetMediaPool()
    root = pool.GetRootFolder()
    folder = None
    for sub in root.GetSubFolderList() or []:
        if sub.GetName() == BIN_NAME:
            folder = sub
            break
    if folder is None:
        folder = pool.AddSubFolder(root, BIN_NAME)
    if folder is None:
        fail("import_failed", "Could not create the '%s' bin." % BIN_NAME)
    previous = pool.GetCurrentFolder()
    pool.SetCurrentFolder(folder)
    try:
        items = pool.ImportMedia(paths)
    finally:
        if previous:
            pool.SetCurrentFolder(previous)
    if not items:
        fail("import_failed", "Resolve could not import the file (unsupported format?).")
    appended = False
    if append and project.GetCurrentTimeline():
        appended = bool(pool.AppendToTimeline(items))
    out({"ok": True, "imported": len(items), "appended": appended, "project": project.GetName(), "bin": BIN_NAME})


def main(argv):
    if not argv:
        fail("bad_args", "usage: send_to_resolve.py status | import [--append] FILE...")
    if argv[0] == "status":
        do_status()
    elif argv[0] == "import":
        append = "--append" in argv
        files = [a for a in argv[1:] if a != "--append"]
        if not files:
            fail("bad_args", "No files given.")
        do_import(files, append)
    else:
        fail("bad_args", "Unknown command %s" % argv[0])


if __name__ == "__main__":
    main(sys.argv[1:])
