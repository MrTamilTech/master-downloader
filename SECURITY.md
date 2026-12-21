# Security

**Please do not report security problems in public issues.**

Report them through GitHub: open this repository's **Security** tab and click **Report a vulnerability**. Only the maintainers can see it. Include the version, what an attacker could do, and the steps to show it.

This is a volunteer project. We try to answer within a week, and we will tell you when a fix is out. You will be credited if you want.

Only the newest release gets fixes.

## What matters most

- **Local API:** listens on `127.0.0.1` only. Requests need a token from a file only you can read, or must come from a browser extension. A web page that gets past this is a serious bug.
- **Phone page:** off by default. Accepts only private network addresses and needs its key. It uses plain HTTP, so someone who can read the traffic on your Wi-Fi can see the key. This is known: do not use it on public Wi-Fi.
- **Downloads:** a server, torrent or feed must never be able to write outside the chosen folder or run anything.
- **Scripts in rules:** these run with your rights, because you wrote them. A way for someone else to add one is a bug.

Any browser extension you have installed can use the local API without the token. This is also known: install only extensions you trust.

Problems in yt-dlp, ffmpeg or libtorrent are best reported to those projects. Tell us too if we should ship a newer version.
