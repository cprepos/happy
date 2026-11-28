//! Addons: server features that live outside the upstream port.
//!
//! - `webapp`: serves a static web app from `HAPPY_STATIC_DIR`, with the server
//!   check on `/` the apps rely on.
//! - `heartbeat`: when a session's socket connected, so a session resumed right
//!   after a stop counts from its new owner's first beat.
//!
//! Upstream code calls in at a handful of places, each listed in
//! docs/addons.md. Settings come from the environment on first use and shared
//! state lives in statics, so `Config` and `App` stay as upstream has them.

pub mod heartbeat;
pub mod webapp;

use crate::config::Config;
use crate::http::Router;

/// Called last from `routes::register`. Replaces the upstream routes the addons
/// answer differently and adds the rest.
pub fn register(r: &mut Router, c: &Config) {
    webapp::register(r, c);
}

/// A setting from the environment; unset and empty are the same.
pub(crate) fn env(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|v| !v.is_empty())
}

/// Drops the routes registered so far for `method` and `pattern`, so the
/// addon's own registration is the one `Router::find` picks.
pub(crate) fn remove_route(r: &mut Router, method: &hyper::Method, pattern: &str) {
    r.routes.retain(|route| !(route.method == *method && route.pattern == pattern));
}
