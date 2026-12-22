//! All Wasmi state, including module preparation, lives on one worker.
//! Only owned bytes cross the thread boundary. Godot never runs on this thread.
use couch_client_core::guest::{preflight, INPUT_LIMIT, MODULE_LIMIT, OUTPUT_LIMIT, OUTPUT_OFFSET};
use godot::prelude::*;
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{sync_channel, Receiver, SyncSender, TryRecvError},
        Arc, Mutex,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use wasmi::{CompilationMode, Config, Engine, Linker, Memory, Module, Store, TypedFunc};

const STARTUP: Duration = Duration::from_secs(1);
const RESPONSE: Duration = Duration::from_millis(32);
const MAX_INPUTS: usize = 8;
const FUEL: u64 = 100_000;

struct Guest {
    store: Store<()>,
    memory: Memory,
    step: TypedFunc<i32, i32>,
}

impl Guest {
    fn load(bytes: &[u8]) -> Option<Self> {
        if !preflight(bytes) {
            return None;
        }
        let mut config = Config::default();
        // Translation belongs to startup. Charge each invocation only for its
        // own execution, even on the first call into a function.
        config
            .allow_start_fn(false)
            .ignore_custom_sections(true)
            .compilation_mode(CompilationMode::Eager)
            .consume_fuel(true);
        let engine = Engine::new(&config);
        let module = Module::new(&engine, bytes).ok()?;
        let mut store = Store::new(&engine, ());
        let instance = Linker::new(&engine)
            .instantiate_and_start(&mut store, &module)
            .ok()?;
        let memory = instance.get_memory(&store, "memory")?;
        let step = instance.get_typed_func(&store, "step").ok()?;
        Some(Self {
            store,
            memory,
            step,
        })
    }

    fn run(&mut self, input: &[u8]) -> Option<Vec<u8>> {
        self.memory.write(&mut self.store, 0, input).ok()?;
        self.store.set_fuel(FUEL).ok()?;
        let size = self.step.call(&mut self.store, input.len() as i32).ok()?;
        let size = usize::try_from(size).ok().filter(|n| *n <= OUTPUT_LIMIT)?;
        let mut output = vec![0; size];
        self.memory
            .read(&self.store, OUTPUT_OFFSET, &mut output)
            .ok()?;
        Some(output)
    }
}

struct Job {
    deadline: Instant,
    inputs: Vec<Vec<u8>>,
}

impl Job {
    fn run(
        &self,
        guest: &mut Guest,
        stopped: &AtomicBool,
        mut now: impl FnMut() -> Instant,
    ) -> Option<Vec<Vec<u8>>> {
        let mut outputs = Vec::with_capacity(self.inputs.len());
        for input in &self.inputs {
            if stopped.load(Ordering::Acquire) || now() > self.deadline {
                return None;
            }
            outputs.push(guest.run(input)?);
        }
        Some(outputs)
    }
}

enum Reply {
    Started,
    Output(Vec<Vec<u8>>),
}

struct Completion {
    finished: Instant,
    reply: Reply,
}

#[derive(Clone)]
struct Control {
    jobs: SyncSender<Option<Job>>,
    stopped: Arc<AtomicBool>,
}

impl Control {
    fn stop(&self) {
        self.stopped.store(true, Ordering::Release);
        // Wake an idle worker. If the mailbox is occupied, it will instead
        // observe cancellation when taking the queued job.
        let _ = self.jobs.try_send(None);
    }
}

// Stop never joins a guest on the rendering path. Keep the thread handles
// until completion so library teardown cannot unload code still in use.
static THREADS: Mutex<Vec<(Control, JoinHandle<()>)>> = Mutex::new(Vec::new());

pub(super) fn shutdown() {
    let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
    for (control, _) in threads.iter() {
        control.stop();
    }
    for (_, handle) in threads.drain(..) {
        let _ = handle.join();
    }
}

fn worker(
    module: Vec<u8>,
    startup: Instant,
    stopped: Arc<AtomicBool>,
    jobs: Receiver<Option<Job>>,
    replies: SyncSender<Completion>,
) -> Option<()> {
    let complete = |deadline, reply| {
        let finished = Instant::now();
        if finished > deadline || stopped.load(Ordering::Acquire) {
            return None;
        }
        replies.try_send(Completion { finished, reply }).ok()
    };
    if stopped.load(Ordering::Acquire) || Instant::now() > startup {
        return None;
    }
    let mut guest = Guest::load(&module)?;
    drop(module);
    complete(startup, Reply::Started)?;
    while let Ok(Some(job)) = jobs.recv() {
        let outputs = job.run(&mut guest, &stopped, Instant::now)?;
        complete(job.deadline, Reply::Output(outputs))?;
    }
    Some(())
}

struct Runner {
    control: Control,
    replies: Receiver<Completion>,
    deadline: Option<Instant>,
}

impl Runner {
    fn start(module: &[u8]) -> Option<Self> {
        if module.is_empty() || module.len() > MODULE_LIMIT {
            return None;
        }
        let deadline = Instant::now() + STARTUP;
        let bytes = module.to_vec();
        let (jobs, rx) = sync_channel(1);
        let (tx, replies) = sync_channel(1);
        let stopped = Arc::new(AtomicBool::new(false));
        let control = Control {
            jobs,
            stopped: stopped.clone(),
        };
        let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
        threads.retain(|(_, thread)| !thread.is_finished());
        let handle = thread::Builder::new()
            .name("predictor".into())
            .spawn(move || {
                worker(bytes, deadline, stopped, rx, tx);
            })
            .ok()?;
        threads.push((control.clone(), handle));
        Some(Self {
            control,
            replies,
            deadline: Some(deadline),
        })
    }

    fn submit(&mut self, inputs: Vec<Vec<u8>>) -> bool {
        if self.deadline.is_some()
            || !(1..=MAX_INPUTS).contains(&inputs.len())
            || inputs.iter().any(|input| input.len() > INPUT_LIMIT)
        {
            return false;
        }
        let deadline = Instant::now() + RESPONSE;
        let job = Job { deadline, inputs };
        if self.control.jobs.try_send(Some(job)).is_err() {
            return false;
        }
        self.deadline = Some(deadline);
        true
    }

    fn poll(&mut self) -> Result<Option<Reply>, ()> {
        let Some(deadline) = self.deadline else {
            return Ok(None);
        };
        // A frame may be longer than the call budget. Judge a delivered
        // completion by its timestamp, then revalidate the picture in the shell.
        match self.replies.try_recv() {
            Ok(done) if done.finished <= deadline => {
                self.deadline = None;
                Ok(Some(done.reply))
            }
            Err(TryRecvError::Empty) if Instant::now() <= deadline => Ok(None),
            _ => Err(()),
        }
    }
}

impl Drop for Runner {
    fn drop(&mut self) {
        self.control.stop();
    }
}

#[derive(GodotClass)]
#[class(base = RefCounted, init)]
struct CouchPredictor {
    runner: Option<Runner>,
}

#[godot_api]
impl CouchPredictor {
    #[func]
    fn startup(&mut self, module: PackedByteArray) -> bool {
        if self.runner.is_some() {
            return false;
        }
        self.runner = Runner::start(module.as_slice());
        self.runner.is_some()
    }

    #[func]
    fn submit(&mut self, inputs: Array<PackedByteArray>) -> bool {
        if inputs.len() > MAX_INPUTS || inputs.iter_shared().any(|bytes| bytes.len() > INPUT_LIMIT)
        {
            return false;
        }
        self.runner.as_mut().is_some_and(|r| {
            r.submit(
                inputs
                    .iter_shared()
                    .map(|bytes| bytes.as_slice().to_vec())
                    .collect(),
            )
        })
    }

    #[func]
    fn take_reply(&mut self) -> Variant {
        match self.runner.as_mut().ok_or(()).and_then(Runner::poll) {
            Ok(None) => Variant::nil(),
            Ok(Some(Reply::Started)) => true.to_variant(),
            Ok(Some(Reply::Output(outputs))) => outputs
                .iter()
                .map(|bytes| PackedByteArray::from(bytes.as_slice()))
                .collect::<Array<_>>()
                .to_variant(),
            Err(()) => {
                self.stop();
                false.to_variant()
            }
        }
    }

    #[func]
    fn stop(&mut self) {
        self.runner = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pending(deadline: Instant) -> (Runner, SyncSender<Completion>, Receiver<Option<Job>>) {
        let (jobs, queued) = sync_channel(1);
        let (tx, replies) = sync_channel(1);
        let control = Control {
            jobs,
            stopped: Arc::new(AtomicBool::new(false)),
        };
        (
            Runner {
                control,
                replies,
                deadline: Some(deadline),
            },
            tx,
            queued,
        )
    }

    #[test]
    fn renderer_never_waits_for_the_worker_or_overwrites_a_call() {
        // Keep both channel ends alive but never run a worker. A blocking
        // implementation would hang here, including on shutdown with a full queue.
        let (mut runner, tx, _queued) = pending(Instant::now() + STARTUP);
        assert!(matches!(runner.poll(), Ok(None)));
        assert!(!runner.submit(vec![vec![1]]));
        assert!(tx
            .try_send(Completion {
                finished: Instant::now(),
                reply: Reply::Started
            })
            .is_ok());
        assert!(matches!(runner.poll(), Ok(Some(Reply::Started))));
        assert!(!runner.submit(vec![]));
        assert!(!runner.submit(vec![vec![2]; MAX_INPUTS + 1]));
        assert!(!runner.submit(vec![vec![2], vec![0; INPUT_LIMIT + 1]]));
        assert!(runner.submit(vec![vec![2]; MAX_INPUTS]));
        assert!(!runner.submit(vec![vec![3]]));
        let stopped = runner.control.stopped.clone();
        drop(runner);
        assert!(stopped.load(Ordering::Acquire));
    }

    #[test]
    fn both_deadlines_use_completion_time_or_expire_an_unanswered_call() {
        for interval in [STARTUP, RESPONSE] {
            let deadline = Instant::now() - interval;
            let (mut runner, _tx, _queued) = pending(deadline);
            assert!(runner.poll().is_err());

            let (mut runner, tx, _queued) = pending(deadline);
            let late = Completion {
                finished: deadline + Duration::from_nanos(1),
                reply: Reply::Output(vec![vec![1], vec![2]]),
            };
            assert!(tx.try_send(late).is_ok());
            assert!(runner.poll().is_err());

            let (mut runner, tx, _queued) = pending(deadline);
            assert!(tx
                .try_send(Completion {
                    finished: deadline,
                    reply: Reply::Output(vec![vec![2]])
                })
                .is_ok());
            assert!(matches!(runner.poll(), Ok(Some(Reply::Output(bytes))) if bytes == [vec![2]]));
        }
    }

    fn conformance() -> Vec<u8> {
        let modules: serde_json::Value = serde_json::from_str(include_str!(
            "../../../docs/vectors/session/guest-module.json"
        ))
        .unwrap();
        let module = modules["conformance"][0]["input"]["module"]
            .as_str()
            .unwrap();
        (0..module.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&module[i..i + 2], 16).unwrap())
            .collect()
    }

    #[test]
    fn one_deadline_for_all_inputs() {
        let mut guest = Guest::load(&conformance()).unwrap();
        let deadline = Instant::now() + RESPONSE;
        let job = Job {
            deadline,
            inputs: vec![vec![1; 24], vec![2; 24]],
        };
        let stopped = AtomicBool::new(false);
        let outputs = job.run(&mut guest, &stopped, || deadline).unwrap();
        assert_eq!((outputs[0][0], outputs[1][0]), (1, 2));
        let mut clock = [deadline, deadline + Duration::from_nanos(1)].into_iter();
        assert!(job
            .run(&mut guest, &stopped, || clock.next().unwrap())
            .is_none());
    }

    #[test]
    fn extension_shutdown_reaps_idle_and_cancelled_workers() {
        let bytes = conformance();
        let idle = Runner::start(&bytes).unwrap();
        let startup = idle.replies.recv_timeout(STARTUP).unwrap();
        assert!(matches!(startup.reply, Reply::Started));
        drop(Runner::start(&bytes).unwrap());
        shutdown();
        assert!(matches!(
            idle.replies.try_recv(),
            Err(TryRecvError::Disconnected)
        ));
        assert!(THREADS.lock().unwrap().is_empty());
    }
}
