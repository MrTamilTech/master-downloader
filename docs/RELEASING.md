# Making a release

Every release must carry the licence texts and the **exact source code** of the GPL programs in it (ffmpeg, and on Windows also yt-dlp.exe). The scripts below do most of that. Do not publish an app without its `-sources.tar` file.

You need the tools from [CONTRIBUTING.md](../CONTRIBUTING.md) and the [GitHub CLI](https://cli.github.com). For Windows also see [Windows/README.md](../Windows/README.md), and run `brew install subversion`.

## 1. Set the version

The number is in these places:

- `scripts/build-app.sh` (`VERSION`)
- `Sources/MasterCore/APIServer.swift` and `Sources/MasterCLI/Format.swift`
- `Windows/src-tauri/Cargo.toml` and `Windows/src-tauri/tauri.conf.json`
- `Extension/chrome/manifest.json`, if the extension changed
- `CHANGELOG.md`

## 2. Test

```bash
swift test
node --test Extension/chrome/tests/grab.test.mjs
(cd Windows/src-tauri && cargo test --locked)
```

## 3. Build the Mac app and collect its sources

Do both on the same Mac, one after the other. **Do not run `brew upgrade` in between:** the sources must match the libraries that went into the app.

```bash
scripts/build-app.sh
scripts/collect-sources.sh mac
ditto -c -k --keepParent "build/Master Downloader.app" "build/Master-Downloader-3.0.0-mac.zip"
```

- `build-app.sh` copies the licences into the app and writes `build/BUNDLED_VERSIONS.txt`. It stops if a library has no folder in `licenses/`. In that case add its licence there and a line in `THIRD_PARTY_NOTICES.md`.
- It also prints the newest macOS version that a bundled library was made for. Homebrew builds libraries for the macOS version you are on. **Write that version in the release notes,** because the app may not start on older ones.
- `collect-sources.sh` reads that list and downloads each source archive from its project, checked against the checksum in the Homebrew formula that was installed. It adds the formulas and their patches. The result is `build/sources/Master-Downloader-3.0.0-mac-sources.tar`.

Then run the app as if this Mac had no Homebrew, and save one clip and one https torrent. This catches anything that still depends on your own Mac:

```bash
MASTERDL_HOME="$(mktemp -d)" sandbox-exec -p '(version 1)(allow default)(deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local"))' "build/Master Downloader.app/Contents/MacOS/Master Downloader"
```

When a library has a new major version, compare its licence file with the one in `licenses/`.

## 4. Build the Windows app and collect its sources

> **Not ready to publish.** See [Open question](#open-question-windows-ffmpeg) first.

```bash
Windows/scripts/build-windows.sh
scripts/collect-sources.sh windows
```

The bundled programs have fixed versions and checksums in `Windows/scripts/tool-versions.sh`. To update them:

1. yt-dlp and deno: take the newest version. `gh api repos/yt-dlp/yt-dlp/releases/latest --jq '.assets[] | .name + " " + .digest'` prints the checksums. Use the same for `denoland/deno`.
2. Python inside yt-dlp.exe: yt-dlp builds with the newest release of the version in its `build.yml`. Find the exact number in the file properties of the `python3xx.dll` that yt-dlp.exe unpacks, and take the checksum of the `.tgz` from python.org.
3. ffmpeg: take the **last build of a month** from [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds/releases). Those stay online for two years, the daily ones for two weeks. The file name contains the ffmpeg commit. The tag points to the commit of the build recipes.
4. Run `Windows/scripts/fetch-tools.sh`. It stops if a checksum is wrong.
5. Write the new library list to `licenses/ffmpeg-windows/LIBRARIES.txt`, from `scripts/collect-sources.sh windows --list`.

After a change to `Cargo.lock`, run `scripts/rust-licenses.py`.

`collect-sources.sh windows` downloads over 100 projects, so it takes a long time and a lot of space. To try it, add `--only 'x264|lame'`.

## 5. Publish

1. Write the release notes: what changed, the macOS version needed, that the app is not notarized, and this line:

   > Source code of the GPL programs in this release is in the attached `-sources.tar` file.

2. Attach the app **and** its sources to the same release. GitHub allows 2 GB for each file.

```bash
cd build
shasum -a 256 Master-Downloader-3.0.0-mac.zip sources/Master-Downloader-3.0.0-mac-sources.tar > SHA256SUMS.txt
gh release create v3.0.0 --draft --title "3.0.0" --notes-file notes.md \
  Master-Downloader-3.0.0-mac.zip sources/Master-Downloader-3.0.0-mac-sources.tar SHA256SUMS.txt
```

3. Download the draft's files on another Mac, follow the install steps in the README, and only then publish.

Keep the source files online for as long as the app they belong to can be downloaded.

## Open question: Windows ffmpeg

The BtbN GPL build contains `libdvdcss`, which reads copy-protected DVDs. Master Downloader does not use it, but giving it to others may not be legal in every country, and it does not fit what the README says about copy protection. Choose one before publishing a Windows installer:

- another ffmpeg build without it that still has x264, or
- BtbN's LGPL build, which has no x264, so exact clips would need another video encoder in the code, or
- an installer without ffmpeg, which asks people to install it.

yt-dlp.exe has a similar question. It is one GPL program made of many parts, and `collect-sources.sh` gets yt-dlp, its Python packages and Python, but not the C libraries inside those packages (such as curl-impersonate and OpenSSL). The simplest answer is to leave it out of the installer: the app downloads it from yt-dlp on first start, as the Mac app does.
