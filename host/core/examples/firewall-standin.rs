//! The library with a stand-in for Windows, whose prompt waits until the caller answers it, so
//! that `tests/unload.rs` can unload a library while a change runs. Not shipped.

#![cfg(unix)]

use std::net::Ipv4Addr;
use std::num::NonZeroU32;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Arc;
use std::time::Duration;

use couch_host_core::firewall::{Prompt, System};

/// How many prompts were shown.
static PROMPTS: AtomicU32 = AtomicU32::new(0);

/// The prompt waits for a byte on this file descriptor.
struct Waiting(i32);

impl System for Waiting {
    fn network(&self, _: &str) -> Option<(Ipv4Addr, NonZeroU32)> {
        Some((Ipv4Addr::new(192, 168, 1, 5), NonZeroU32::new(7).unwrap()))
    }

    fn query(&self, _: &str, _: Duration, _: &AtomicBool) -> Option<String> {
        None
    }

    fn elevate(&self, _: &str, _: Duration) -> Prompt {
        PROMPTS.fetch_add(1, Ordering::SeqCst);
        let mut answer = 0u8;
        // SAFETY: one byte into a buffer of one. A closed pipe answers too.
        unsafe { libc::read(self.0, std::ptr::from_mut(&mut answer).cast(), 1) };
        // Refused, so that the result is one that only a finished change gives.
        Prompt::Refused
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        Some(Vec::new())
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        Some(Vec::new())
    }
}

/// Makes the host of `handle` ask the stand-in.
#[no_mangle]
pub extern "C" fn standin_install(handle: u64, prompt: i32) -> i32 {
    couch_host_core::use_firewall_system(handle, Arc::new(Waiting(prompt)))
}

#[no_mangle]
pub extern "C" fn standin_prompts() -> u32 {
    PROMPTS.load(Ordering::SeqCst)
}
