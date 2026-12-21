//! Download queue, file downloader (multi-connection, multi-network),
//! link classification, persistence, local REST API (127.0.0.1:api_port()).
pub mod api;
pub mod classify;
pub mod http;
pub mod manager;
pub mod names;
pub mod net;
pub mod store;

pub use manager::{manager, Manager};
