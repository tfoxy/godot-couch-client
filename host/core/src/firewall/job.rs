//! What the host knows of the firewall, and the thread that reads or changes it.
//!
//! A reading belongs to its host, whose last release ends and joins it. A change cannot be
//! ended: its elevated process is out of reach, and no caller can wait for the Windows prompt.
//! So its thread is left to end by itself, after the library has pinned its own file.

use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};

use serde_json::{json, Value};

use super::{change, read, Report, System, Target, PROFILES};

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum Work {
    Read,
    Fix,
}

/// The firewall's part of the host's state. One per process, as a change can outlive its host.
pub(crate) struct Shared {
    /// Grows whenever what was asked before stops mattering: another host, program or port.
    subject: u64,
    report: Report,
    result: &'static str,
    reading: bool,
    /// A change runs, of this host or of an earlier one.
    changing: bool,
}

impl Shared {
    pub(crate) const fn new() -> Self {
        Self {
            subject: 0,
            report: Report::UNKNOWN,
            result: "",
            reading: false,
            changing: false,
        }
    }

    pub(crate) fn busy(&self) -> bool {
        self.reading || self.changing
    }

    pub(crate) fn state(&self) -> Value {
        let busy = match (self.changing, self.reading) {
            (true, _) => "fix",
            (_, true) => "read",
            _ => "",
        };
        let profiles = |bits: u8| {
            PROFILES
                .into_iter()
                .enumerate()
                .filter_map(|(at, name)| (bits & (1 << at) != 0).then_some(name))
                .collect::<Vec<_>>()
        };
        json!({"verdict": self.report.verdict.name(), "busy": busy, "result": self.result,
            "system": self.report.system, "command": self.report.command,
            "blocking": self.report.blocking, "allowed": profiles(self.report.allowed),
            "networks": profiles(self.report.networks)})
    }

    /// Forgets the report and the result, and whatever still runs will not set them. `true`
    /// when the state changed.
    pub(crate) fn forget(&mut self) -> bool {
        let changed = self.report != Report::UNKNOWN || !self.result.is_empty();
        self.subject += 1;
        self.report = Report::UNKNOWN;
        self.result = "";
        changed
    }

    /// Marks `work` as running. Its outcome is taken only for the subject this gives.
    pub(crate) fn begin(&mut self, work: Work) -> u64 {
        match work {
            Work::Read => self.reading = true,
            Work::Fix => self.changing = true,
        }
        self.result = "";
        self.subject
    }

    /// The end of `work`. Without a reading, as after a refused prompt, the earlier one stays.
    pub(crate) fn end(
        &mut self,
        work: Work,
        subject: u64,
        report: Option<Report>,
        result: &'static str,
    ) {
        match work {
            Work::Read => self.reading = false,
            Work::Fix => self.changing = false,
        }
        if subject == self.subject {
            if let Some(report) = report {
                self.report = report;
            }
            self.result = result;
        }
    }
}

/// The thread of a reading.
pub(crate) struct Reading {
    cancel: Arc<AtomicBool>,
    thread: JoinHandle<()>,
}

impl Reading {
    /// Ends its process, when it still runs, and joins the thread.
    pub(crate) fn end(self) {
        self.cancel.store(true, Ordering::SeqCst);
        let _ = self.thread.join();
    }
}

/// Does `work` on a thread of its own and hands the outcome to `done` there. A change gives no
/// [`Reading`]: nobody waits for it.
pub(crate) fn spawn(
    system: Arc<dyn System>,
    target: Target,
    host: String,
    work: Work,
    done: impl FnOnce(Option<Report>, &'static str) + Send + 'static,
) -> std::io::Result<Option<Reading>> {
    let cancel = Arc::new(AtomicBool::new(false));
    let cancelled = Arc::clone(&cancel);
    let thread = thread::Builder::new()
        .name("couch-host-firewall".into())
        .spawn(move || {
            let outcome = catch_unwind(AssertUnwindSafe(|| {
                let network = system.network(&host);
                match work {
                    Work::Read => (Some(read(&*system, &target, network, &cancelled)), ""),
                    Work::Fix => {
                        let outcome = change(&*system, &target, network);
                        (outcome.report, outcome.result)
                    }
                }
            }));
            // A panic must not leave the host busy for good.
            let (report, result) = outcome.unwrap_or_else(|_| {
                let result = if work == Work::Fix { "unknown" } else { "" };
                (Some(Report::UNKNOWN), result)
            });
            done(report, result);
        })?;
    Ok((work == Work::Read).then_some(Reading { cancel, thread }))
}
