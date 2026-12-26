//! `CouchNet`: the evidence about one host, gathered off the main thread, and its verdict.
mod marks;
mod probe;
mod verdict;

use godot::prelude::*;
use probe::Request;
use serde_json::Value;
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{sync_channel, Receiver},
        Arc, Mutex,
    },
    thread::{self, JoinHandle},
};

// Cancellation never joins on the caller's thread. Keep the handles until the threads end so
// library teardown cannot unload code still in use.
static THREADS: Mutex<Vec<(Arc<AtomicBool>, JoinHandle<()>)>> = Mutex::new(Vec::new());

pub(super) fn shutdown() {
    let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
    for (cancelled, _) in threads.iter() {
        cancelled.store(true, Ordering::Release);
    }
    for (_, handle) in threads.drain(..) {
        let _ = handle.join();
    }
}

/// One run. Dropping it cancels it.
struct Task {
    cancelled: Arc<AtomicBool>,
    replies: Receiver<Value>,
    result: Option<Value>,
}

impl Task {
    fn start(request: Request, discovery_ports: &'static [u16]) -> Option<Self> {
        let cancelled = Arc::new(AtomicBool::new(false));
        let stop = cancelled.clone();
        let (tx, replies) = sync_channel(1);
        let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
        threads.retain(|(_, thread)| !thread.is_finished());
        let handle = thread::Builder::new()
            .name("net-check".into())
            .spawn(move || {
                if let Some(facts) = probe::gather(&request, discovery_ports, &stop) {
                    let report = verdict::judge(&facts, std::env::consts::OS).report(&facts);
                    let _ = tx.try_send(report);
                }
            })
            .ok()?;
        threads.push((cancelled.clone(), handle));
        Some(Self {
            cancelled,
            replies,
            result: None,
        })
    }

    fn poll(&mut self) -> Option<&Value> {
        if self.cancelled.load(Ordering::Acquire) {
            return None;
        }
        if self.result.is_none() {
            self.result = self.replies.try_recv().ok();
        }
        self.result.as_ref()
    }

    fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }
}

impl Drop for Task {
    fn drop(&mut self) {
        self.cancel();
    }
}

#[derive(GodotClass)]
#[class(base = RefCounted, init)]
struct CouchNet {
    task: Option<Task>,
}

#[godot_api]
impl CouchNet {
    /// Takes `{"host": "<IPv4 literal>", "port": n, "timeoutMs": 4500}`. One run per object.
    #[func]
    fn start(&mut self, request: String) -> bool {
        if self.task.is_some() {
            return false;
        }
        self.task = Request::parse(&request).and_then(|r| Task::start(r, &probe::DISCOVERY_PORTS));
        self.task.is_some()
    }

    /// Null while running or once cancelled, then `{verdict, certain, facts}`.
    #[func]
    fn poll(&mut self) -> Variant {
        self.task
            .as_mut()
            .and_then(Task::poll)
            .map_or_else(Variant::nil, |value| crate::json_variant(value.clone()))
    }

    #[func]
    fn cancel(&mut self) {
        if let Some(task) = &self.task {
            task.cancel();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        net::{Ipv4Addr, TcpListener, UdpSocket},
        time::{Duration, Instant},
    };

    // A real host may be listening on this machine's discovery ports.
    const NO_PORTS: &[u16] = &[];

    fn request(port: u16) -> Request {
        Request::parse(&format!(r#"{{"host":"127.0.0.1","port":{port}}}"#)).unwrap()
    }

    fn closed_port() -> u16 {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        listener.local_addr().unwrap().port()
    }

    fn finish(task: &mut Task) -> Value {
        let started = Instant::now();
        loop {
            if let Some(value) = task.poll() {
                return value.clone();
            }
            assert!(started.elapsed() < Duration::from_secs(10), "no result");
            thread::sleep(Duration::from_millis(5));
        }
    }

    /// Takes this run's thread from the shared list, so that its end can be awaited.
    fn thread_of(cancelled: &Arc<AtomicBool>) -> JoinHandle<()> {
        let mut threads = THREADS.lock().unwrap();
        let index = threads
            .iter()
            .position(|(flag, _)| Arc::ptr_eq(flag, cancelled))
            .expect("registered thread");
        threads.swap_remove(index).1
    }

    #[test]
    fn loopback_ok() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let value = finish(&mut Task::start(request(port), NO_PORTS).unwrap());
        assert_eq!(value["verdict"], "reachable", "{value}");
        assert_eq!(value["certain"], true);
        assert_eq!(value["facts"]["tcp"]["result"], "ok");
        assert_eq!(value["facts"]["onLink"], true);
        assert_eq!(value["facts"]["source"], "127.0.0.1");
    }

    #[test]
    fn loopback_refused() {
        let value = finish(&mut Task::start(request(closed_port()), NO_PORTS).unwrap());
        assert_eq!(value["verdict"], "not_listening", "{value}");
        assert_eq!(value["facts"]["tcp"]["result"], "refused");
    }

    #[test]
    fn loopback_other_port() {
        let host = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let ports: &'static [u16] = vec![host.local_addr().unwrap().port()].leak();
        host.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let answer = thread::spawn(move || {
            let mut bytes = [0; 64];
            let (size, from) = host.recv_from(&mut bytes).unwrap();
            assert_eq!(&bytes[..size], br#"{"t":"couchcoop-discover","v":1}"#);
            host.send_to(
                br#"{"t":"couchcoop-host","v":1,"host":"127.0.0.1","port":4321,"url":null,"name":null}"#,
                from,
            )
            .unwrap();
        });
        let value = finish(&mut Task::start(request(closed_port()), ports).unwrap());
        answer.join().unwrap();
        assert_eq!(value["verdict"], "other_port", "{value}");
        assert_eq!(value["port"], 4321);
    }

    // A refused run stays in flight while it waits for discovery answers.
    #[test]
    fn cancel_in_flight() {
        let mut task = Task::start(request(closed_port()), NO_PORTS).unwrap();
        let handle = thread_of(&task.cancelled);
        thread::sleep(Duration::from_millis(100));
        assert!(!handle.is_finished(), "the run ended before the cancel");
        let cancel = Instant::now();
        task.cancel();
        handle.join().unwrap();
        let took = cancel.elapsed();
        assert!(took < Duration::from_millis(50), "{took:?}");
        assert!(task.poll().is_none());
    }

    #[test]
    fn drop_during_run() {
        let task = Task::start(request(closed_port()), NO_PORTS).unwrap();
        let handle = thread_of(&task.cancelled);
        thread::sleep(Duration::from_millis(100));
        assert!(!handle.is_finished(), "the run ended before the drop");
        let dropped = Instant::now();
        drop(task);
        handle.join().unwrap();
        let took = dropped.elapsed();
        assert!(took < Duration::from_millis(50), "{took:?}");
    }
}
