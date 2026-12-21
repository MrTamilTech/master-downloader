//! Master Downloader for Windows. Entry point: starts the engine, media and platform layers.
pub mod model;
pub mod engine;
pub mod media;
pub mod platform;

pub fn run() {
    platform::run();
}
