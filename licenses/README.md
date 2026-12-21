Licence texts of the software that Master Downloader includes. What each part is, and where it is used: [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

- One folder for each Homebrew package in the Mac app, with the same name as the package. `scripts/build-app.sh` stops if one is missing.
- `yt-dlp` is downloaded by the app and not included. `rust-crates` is for the Windows app. `rust-crates` is written by `scripts/rust-licenses.py`.
