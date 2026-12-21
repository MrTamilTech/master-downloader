# librqbit, with changes

This folder is a copy of the Rust crate `librqbit` 9.1.0 by Igor Katson, from https://github.com/ikatson/rqbit (commit `4309d38769ef93f6ee4f01a1ab147009a197fa8f`, folder `crates/librqbit`), as published on crates.io.

Copyright 2021 Igor Katson. Licensed under the Apache License, Version 2.0. The full text is in [LICENSE](LICENSE).

**Master Downloader changed these files:**

| File | Change |
|---|---|
| `src/stream_connect.rs` | Adds a hook that lets the app open outgoing peer connections itself, so each one can use a chosen network. Marked "Master Downloader patch". |
| `src/lib.rs` | Exports the hook: `TcpConnectFuture`, `TcpConnectGuard`, `TcpConnectHook`, `set_tcp_connect_hook`. |

`LICENSE` and this file were added. The web interface (`webui/`), which this app does not use, was removed. Everything else is as published. The changes are under the same licence.
