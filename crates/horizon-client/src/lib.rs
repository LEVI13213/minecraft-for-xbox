//! Gameplay and startup, above the reusable client library.
// No `#![recursion_limit]` or other inner attribute horizon-mixins doesn't know here: the
// launcher's horizon-mixins then rejects every native mod targeting this crate (#8169).
// `deny`, not `forbid`: the two places that load a native mod's library
// (`game/prebuilt_mods.rs`, `game/sdk_mods.rs`) call through the mod ABI's
// `unsafe fn`s and say `#[allow(unsafe_code)]` for exactly that call. `forbid`
// would reject that allow and, with it, every desktop build of this crate.
#![cfg_attr(
    not(any(target_os = "android", target_vendor = "uwp")),
    deny(unsafe_code)
)]
extern crate self as horizon_client;
pub use horizon_client_lib::*;
pub mod entry;
pub mod game;
mod horizon_look;
pub mod mod_api;

#[cfg(test)]
mod brewing_speed_load_tests;
#[cfg(test)]
mod living_death_tests;
