//! The released archive of a static library: what names it, when a build may
//! link it, and how it reaches the machine that links it.
//!
//! A build script asks three things. What would I build ([`Identity`])? Is
//! there a released archive of that which fits this build ([`Pins::choose`])?
//! Where is it on this machine ([`obtain`])? The release command asks for the
//! other half: make the archive ([`pack`]). A build from source takes turns with
//! the others on the machine ([`BuildLock`]).

mod fetch;
mod identity;
mod lock;
mod pack;
mod pins;
mod toolchain;

pub use fetch::{cache_root, obtain, Curl, Fetch};
pub use identity::{digest_files, sha256_hex, Identity};
pub use lock::{BuildLock, ChildHold};
pub use pack::pack;
pub use pins::{Build, Choice, Pin, Pins};
pub use toolchain::{glibc_of, CFlags, Version};
