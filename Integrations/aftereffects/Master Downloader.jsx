// Master Downloader panel for After Effects (ScriptUI, dockable).
// Install: copy to  /Applications/Adobe After Effects <version>/Scripts/ScriptUI Panels/  and restart After Effects,
// then Window > Master Downloader.jsx. Needs Preferences > Scripting & Expressions > "Allow Scripts to Write Files and Access Network".
// ExtendScript (ES3): no let/const/arrow functions.

(function (thisObj) {
    var CLI = "/Applications/Master Downloader.app/Contents/Helpers/masterdl";
    var QUALITIES = ["", "2160", "1440", "1080", "720", "480"]; // same order as the list in the panel
    var HELP = "1. Put Master Downloader in the Applications folder and open it.\n\n" +
        "2. In After Effects open Settings, Scripting & Expressions. Turn on Allow Scripts to Write Files and Access Network.\n\n" +
        "3. Paste a link and press Download and import. After Effects waits until the file is ready, so use this for short clips. " +
        "For big files, download in Master Downloader first and import as usual.";

    function shq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

    function trim(s) { return String(s).replace(/^\s+|\s+$/g, ""); }

    function scriptsAllowed() {
        try { return app.preferences.getPrefAsLong("Main Pref Section", "Pref_SCRIPTING_FILE_NETWORK_SECURITY") === 1; }
        catch (e) { return false; } // never set yet: it is off
    }

    // What still has to be set up, or "" when all is ready.
    function setupProblem() {
        if (!File(CLI).exists) { return "Master Downloader isn't in the Applications folder. Press Setup help."; }
        if (!scriptsAllowed()) { return "After Effects doesn't let scripts run downloads yet. Press Setup help, step 2."; }
        return "";
    }

    function validTime(s) { return s === "" || /^(\d+:){0,2}\d+(\.\d+)?$/.test(s); }

    function buildUI(thisObj) {
        var win = (thisObj instanceof Panel) ? thisObj : new Window("palette", "Master Downloader", undefined, { resizeable: true });
        win.orientation = "column";
        win.alignChildren = ["fill", "top"];
        win.margins = 12;
        win.spacing = 8;

        win.add("statictext", undefined, "Link");
        var url = win.add("edittext", undefined, "");
        url.helpTip = "Paste a video or file link";

        var row = win.add("group");
        row.orientation = "row";
        row.alignChildren = ["fill", "center"];
        var mode = row.add("dropdownlist", undefined, ["Video", "Sound only", "Clip"]);
        mode.selection = 0;
        mode.helpTip = "What to save. Sound only is a WAV file.";
        var quality = row.add("dropdownlist", undefined, ["Best", "2160p", "1440p", "1080p", "720p", "480p"]);
        quality.selection = 0;
        quality.helpTip = "Quality";

        var clip = win.add("group");
        clip.orientation = "row";
        clip.add("statictext", undefined, "Start");
        var inField = clip.add("edittext", undefined, "");
        inField.characters = 7;
        clip.add("statictext", undefined, "End");
        var outField = clip.add("edittext", undefined, "");
        outField.characters = 7;
        inField.helpTip = outField.helpTip = "Seconds or minutes, like 80 or 1:20";
        clip.enabled = false;

        var go = win.add("button", undefined, "Download and import");
        var status = win.add("statictext", undefined, setupProblem() || "Ready", { multiline: true });
        status.preferredSize = [220, 40];

        var help = win.add("button", undefined, "Setup help");
        help.alignment = ["left", "top"];
        help.onClick = function () { alert(HELP, "Master Downloader setup"); status.text = setupProblem() || "Ready"; };

        mode.onChange = function () {
            var m = mode.selection.index;
            clip.enabled = (m === 2);
            quality.enabled = (m !== 1);
        };

        go.onClick = function () {
            var link = trim(url.text);
            if (link === "") { status.text = "Paste a link first"; return; }
            var m = mode.selection.index;
            var s = trim(inField.text), e = trim(outField.text);
            if (!validTime(s) || !validTime(e)) { status.text = "Write Start and End as seconds or minutes, like 80 or 1:20."; return; }
            if (m === 2 && s === "" && e === "") { status.text = "Enter a start time, an end time or both."; return; }
            var problem = setupProblem();
            if (problem !== "") { status.text = problem; return; }

            var cmd = shq(CLI) + " add " + shq(link);
            if (m === 1) { cmd += " --audio wav"; }
            else {
                if (quality.selection.index > 0) { cmd += " --quality " + QUALITIES[quality.selection.index]; }
                if (m === 2) { cmd += " --clip " + shq((s === "" ? "0" : s) + "-" + e); }
            }
            cmd += " --wait 2>&1";

            go.enabled = false;
            status.text = "Downloading. After Effects waits until the file is ready.";
            win.layout.layout(true);
            var out;
            try { out = system.callSystem("/bin/zsh -lc " + shq(cmd)); }
            catch (err) { out = ""; status.text = "Couldn't start the download. " + err; }
            go.enabled = true;
            if (out === "") { return; }

            // masterdl prints the final file path as the last line; anything else is an error message.
            var lines = trim(out).split(/\r?\n/);
            var path = trim(lines[lines.length - 1]);
            var f = new File(path);
            if (path.charAt(0) !== "/" || !f.exists) { status.text = "The download failed. " + trim(out).substr(0, 300); return; }
            try {
                app.beginUndoGroup("Import from Master Downloader");
                var item = app.project.importFile(new ImportOptions(f));
                app.endUndoGroup();
                status.text = "Imported " + f.displayName;
            } catch (err2) {
                try { app.endUndoGroup(); } catch (e3) {}
                status.text = "Downloaded to " + path + ", but After Effects couldn't import it. " + err2;
            }
        };

        win.layout.layout(true);
        win.onResizing = win.onResize = function () { this.layout.resize(); };
        return win;
    }

    var w = buildUI(thisObj);
    if (w instanceof Window) { w.center(); w.show(); }
})(this);
