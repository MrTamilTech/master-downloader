//! Download queue, file downloader (multi-connection, multi-network),
//! link classification, persistence, local REST API (127.0.0.1:api_port()).
pub mod api;
pub mod classify;
pub mod disk;
pub mod fresh;
pub mod http;
pub mod manager;
pub mod names;
pub mod net;
pub mod queue;
pub mod store;
pub mod update;

pub use manager::{manager, Manager};
