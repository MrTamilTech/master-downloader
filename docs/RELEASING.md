# Making a release

Every release must carry the licence texts and the **exact source code** of the GPL programs in it (ffmpeg, in the Mac app). The scripts below do most of that. Do not publish an app without its `-sources.tar` file.

You need the tools from [CONTRIBUTING.md](../CONTRIBUTING.md) and the [GitHub CLI](https://cli.github.com). For Windows also see [Windows/README.md](../Windows/README.md).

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
ditto -c -k --keepParent "build/Master Downloader.app" "build/Master-Downloader-3.1.0-mac.zip"
```

- `build-app.sh` copies the licences into the app and writes `build/BUNDLED_VERSIONS.txt`. It stops if a library has no folder in `licenses/`. In that case add its licence there and a line in `THIRD_PARTY_NOTICES.md`.
- It also prints the newest macOS version that a bundled library was made for. Homebrew builds libraries for the macOS version you are on. **Write that version in the release notes,** because the app may not start on older ones.
- `collect-sources.sh` reads that list and downloads each source archive from its project, checked against the checksum in the Homebrew formula that was installed. It adds the formulas and their patches. The result is `build/sources/Master-Downloader-3.1.0-mac-sources.tar`.

Then run the app as if this Mac had no Homebrew, and save one clip and one https torrent. This catches anything that still depends on your own Mac:

```bash
MASTERDL_HOME="$(mktemp -d)" sandbox-exec -p '(version 1)(allow default)(deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local"))' "build/Master Downloader.app/Contents/MacOS/Master Downloader"
```

When a library has a new major version, compare its licence file with the one in `licenses/`.

## 4. Build the Windows app

```bash
Windows/scripts/build-windows.sh
```

- The installer contains deno, whose version and checksum are in `Windows/scripts/tool-versions.sh`.
- **yt-dlp and ffmpeg are not in the installer.** The app gets them from their projects on first start. They are GPL builds, and that ffmpeg contains `libdvdcss`, which we do not want to give out ourselves. The ffmpeg address and checksum are in `Windows/src-tauri/src/media/tools.rs`. Take the **last build of a month** from [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds/releases): those stay online for two years, the daily ones for two weeks. Then run `cargo test --test ffmpeg_fetch -- --ignored`.
- After a change to `Cargo.lock`, run `scripts/rust-licenses.py`.

**An update must replace the old app, never sit next to it.** Do not change these: on the Mac the name and `CFBundleIdentifier` in `scripts/build-app.sh`; on Windows `productName`, `mainBinaryName`, `identifier` and `installMode` in `tauri.conf.json`.

## 5. Publish

1. Write the release notes: what changed, the macOS version needed, that the app is not notarized, and this line:

   > Source code of the GPL programs in this release is in the attached `-sources.tar` file.

2. Attach the app **and** its sources to the same release. GitHub allows 2 GB for each file.

```bash
cd build
cp "../Windows/dist/Master Downloader_3.1.0_x64-setup.exe" Master-Downloader-3.1.0-windows-setup.exe
shasum -a 256 Master-Downloader-3.1.0-{mac.zip,windows-setup.exe} > SHA256SUMS.txt
gh release create v3.1.0 --draft --title "3.1.0" --notes-file notes.md \
  Master-Downloader-3.1.0-mac.zip sources/Master-Downloader-3.1.0-mac-sources.tar Master-Downloader-3.1.0-windows-setup.exe SHA256SUMS.txt
```

3. Download the draft's files on another Mac, follow the install steps in the README, and only then publish.

`scripts/install-mac.sh` finds the newest release by the file name `*-mac.zip` and checks it against `SHA256SUMS.txt`, so keep those names.

Keep the source files online for as long as the app they belong to can be downloaded.
