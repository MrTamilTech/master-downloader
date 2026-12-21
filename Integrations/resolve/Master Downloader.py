# Master Downloader for DaVinci Resolve
# Workspace > Scripts > Master Downloader
#
# Paste a link, pick Video / Audio / Clip, press "Download & Import": the file is downloaded by the
# Master Downloader app (it must be running) and imported into the current project's media pool,
# in a bin called "Master Downloader". Runs inside Resolve (internal scripting, Free or Studio).
# Standard library only, Python 3.6+.

import json
import os
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

BIN_NAME = "Master Downloader"
HOME = os.environ.get("MASTERDL_HOME") or os.path.expanduser("~/Library/Application Support/Master Downloader")


# ------------------------------------------------------------------ Master Downloader API

class ApiError(Exception):
    pass


def api_config():
    try:
        with open(os.path.join(HOME, "api.json")) as f:
            cfg = json.load(f)
        return int(cfg.get("port", 47913)), cfg["token"]
    except Exception:
        raise ApiError("Master Downloader is not set up yet. Open Master Downloader.app once, then try again.")


def api(method, path, body=None, timeout=15):
    port, token = api_config()
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request("http://127.0.0.1:%d%s" % (port, path), data=data, method=method)
    req.add_header("X-MasterDL-Token", token)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        try:
            msg = json.loads(e.read().decode()).get("error", "")
        except Exception:
            msg = ""
        raise ApiError(msg or "Master Downloader answered HTTP %d." % e.code)
    except (urllib.error.URLError, OSError):
        raise ApiError("Master Downloader is not running. Open Master Downloader.app, then try again.")


def parse_time(text):
    """'90', '1:20', '1:02:03.5' -> seconds (float) or None when empty."""
    text = (text or "").strip()
    if not text:
        return None
    secs = 0.0
    for part in text.split(":"):
        secs = secs * 60 + float(part)
    return secs


def add_request(url, mode, quality, start, end):
    req = {"url": url, "source": "api", "allow_duplicate": True}
    if mode == "Audio":
        req.update(kind="audio", audio_format="wav")
    else:
        req.update(kind="video", container="mp4")
        if quality and quality != "Best":
            req["quality"] = quality.replace("p", "")
        if mode == "Clip":
            if start is not None:
                req["clip_start"] = start
            if end is not None:
                req["clip_end"] = end
    return req


def download(request, on_progress):
    """Adds the job, waits for it, returns the output path."""
    job = api("POST", "/add", request)["job"]
    while True:
        res = api("GET", "/jobs/%s/wait?timeout=2" % job["id"], timeout=30)
        job = res["job"]
        status = job.get("status")
        if status == "completed":
            path = job.get("outputPath")
            if not path or not os.path.exists(path):
                raise ApiError("The download finished but the file was not found.")
            return path
        if status in ("failed", "canceled"):
            raise ApiError(job.get("error") or "The download %s." % status)
        on_progress(job)


# ------------------------------------------------------------------ Resolve import

def import_files(resolve, paths, append):
    pm = resolve.GetProjectManager()
    project = pm.GetCurrentProject() if pm else None
    if not project:
        raise ApiError("Open a project in Resolve first.")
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
        raise ApiError("Could not create the '%s' bin." % BIN_NAME)
    previous = pool.GetCurrentFolder()
    pool.SetCurrentFolder(folder)
    try:
        items = pool.ImportMedia(list(paths))
    finally:
        if previous:
            pool.SetCurrentFolder(previous)
    if not items:
        raise ApiError("Resolve could not import this file (unsupported format?).")
    added = False
    if append:
        if project.GetCurrentTimeline():
            added = bool(pool.AppendToTimeline(items))
        else:
            raise ApiError("Imported, but there is no current timeline to append to.")
    return len(items), added


# ------------------------------------------------------------------ window

def clipboard_url():
    try:
        text = subprocess.check_output(["pbpaste"], timeout=2).decode("utf-8", "ignore").strip()
        if text.startswith(("http://", "https://", "magnet:")) and "\n" not in text:
            return text
    except Exception:
        pass
    return ""


def run_window(fusion, bmd, resolve):
    ui = fusion.UIManager
    disp = bmd.UIDispatcher(ui)
    qualities = ["Best", "2160p", "1440p", "1080p", "720p", "480p"]
    win = disp.AddWindow(
        {"ID": "MasterDL", "WindowTitle": "Master Downloader", "Geometry": [300, 300, 480, 250]},
        ui.VGroup([
            ui.LineEdit({"ID": "url", "PlaceholderText": "Paste a video or file link", "Text": clipboard_url()}),
            ui.HGroup({"Weight": 0}, [
                ui.Label({"Text": "Mode", "Weight": 0}),
                ui.ComboBox({"ID": "mode", "Weight": 1}),
                ui.Label({"Text": "Quality", "Weight": 0}),
                ui.ComboBox({"ID": "quality", "Weight": 1}),
            ]),
            ui.HGroup({"Weight": 0}, [
                ui.Label({"Text": "Start", "Weight": 0}),
                ui.LineEdit({"ID": "start", "PlaceholderText": "1:20", "Enabled": False}),
                ui.Label({"Text": "End", "Weight": 0}),
                ui.LineEdit({"ID": "end", "PlaceholderText": "2:05", "Enabled": False}),
            ]),
            ui.CheckBox({"ID": "append", "Text": "Also add to the current timeline", "Weight": 0}),
            ui.Button({"ID": "go", "Text": "Download & Import", "Weight": 0}),
            ui.Label({"ID": "status", "Text": "Ready.", "Alignment": {"AlignHCenter": True}, "WordWrap": True}),
        ]),
    )
    itm = win.GetItems()
    for m in ("Video", "Audio", "Clip"):
        itm["mode"].AddItem(m)
    for q in qualities:
        itm["quality"].AddItem(q)
    busy = {"on": False}

    def say(text):
        itm["status"].Text = text

    def on_mode(ev):
        mode = itm["mode"].CurrentText
        itm["quality"].Enabled = mode != "Audio"
        itm["start"].Enabled = itm["end"].Enabled = mode == "Clip"

    def work(request, append):
        try:
            def progress(job):
                pct = int(float(job.get("progress") or 0) * 100)
                say("%s %d%%" % ("Processing" if job.get("status") == "processing" else "Downloading", pct))
            path = download(request, progress)
            say("Importing...")
            count, added = import_files(resolve, [path], append)
            say("Imported %s into bin '%s'%s." % (os.path.basename(path), BIN_NAME, " and timeline" if added else ""))
        except ApiError as e:
            say(str(e))
        except Exception as e:  # never let a thread die silently
            say("Error: %s" % e)
        finally:
            busy["on"] = False
            itm["go"].Enabled = True

    def on_go(ev):
        if busy["on"]:
            return
        url = itm["url"].Text.strip()
        if not url:
            say("Paste a link first.")
            return
        mode = itm["mode"].CurrentText
        try:
            start, end = parse_time(itm["start"].Text), parse_time(itm["end"].Text)
        except ValueError:
            say("Start / End: use seconds or m:ss, e.g. 1:20.")
            return
        if mode == "Clip" and start is None and end is None:
            say("Enter a start and/or end time for the clip.")
            return
        busy["on"] = True
        itm["go"].Enabled = False
        say("Adding to Master Downloader...")
        request = add_request(url, mode, itm["quality"].CurrentText, start, end)
        threading.Thread(target=work, args=(request, bool(itm["append"].Checked)), daemon=True).start()

    def on_close(ev):
        disp.ExitLoop()

    win.On.MasterDL.Close = on_close
    win.On.go.Clicked = on_go
    win.On.mode.CurrentIndexChanged = on_mode
    win.Show()
    disp.RunLoop()
    win.Hide()


try:
    _in_resolve = fusion is not None and bmd is not None  # noqa: F821 (globals provided by Resolve)
except NameError:
    _in_resolve = False

if _in_resolve:
    _resolve = globals().get("resolve") or bmd.scriptapp("Resolve")  # noqa: F821
    run_window(fusion, bmd, _resolve)  # noqa: F821
elif __name__ == "__main__":
    print("Run this script from DaVinci Resolve: Workspace > Scripts > Master Downloader.")
    sys.exit(1)
