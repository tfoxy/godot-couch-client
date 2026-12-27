//! `CouchQr`: QR codes from 8-bit luma frames, decoded off the main thread.
use couch_qr::{decode, fits};
use godot::prelude::*;
use std::{
    sync::{
        mpsc::{sync_channel, Receiver, TryRecvError},
        Mutex,
    },
    thread::{self, JoinHandle},
};

// A decode is short and owns its frame. Keep the handle until it ends so library teardown
// cannot unload code still in use.
static THREADS: Mutex<Vec<JoinHandle<()>>> = Mutex::new(Vec::new());

pub(super) fn shutdown() {
    let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
    for handle in threads.drain(..) {
        let _ = handle.join();
    }
}

#[derive(Default)]
struct Decoder {
    running: Option<Receiver<Option<String>>>,
    texts: Vec<String>,
}

impl Decoder {
    fn collect(&mut self) {
        let Some(running) = &self.running else {
            return;
        };
        match running.try_recv() {
            Err(TryRecvError::Empty) => return,
            Ok(text) => self.texts.extend(text),
            // The decoder gave up on this frame; the next one can follow.
            Err(TryRecvError::Disconnected) => {}
        }
        self.running = None;
    }

    fn submit(&mut self, luma: &[u8], width: usize, height: usize) -> bool {
        self.collect();
        if self.running.is_some() || !fits(luma.len(), width, height) {
            return false;
        }
        let frame = luma.to_vec();
        let (tx, rx) = sync_channel(1);
        let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
        threads.retain(|thread| !thread.is_finished());
        let Ok(handle) = thread::Builder::new()
            .name("qr-decode".into())
            .spawn(move || {
                let _ = tx.try_send(decode(&frame, width, height));
            })
        else {
            return false;
        };
        threads.push(handle);
        self.running = Some(rx);
        true
    }

    fn take(&mut self) -> Vec<String> {
        self.collect();
        std::mem::take(&mut self.texts)
    }
}

#[derive(GodotClass)]
#[class(base = RefCounted, init)]
struct CouchQr {
    decoder: Decoder,
}

#[godot_api]
impl CouchQr {
    /// False while a frame is being decoded, or when the size does not match the bytes or is
    /// outside 64 to 1920 on a side.
    #[func]
    fn submit(&mut self, luma: PackedByteArray, width: i64, height: i64) -> bool {
        let (Ok(width), Ok(height)) = (usize::try_from(width), usize::try_from(height)) else {
            return false;
        };
        self.decoder.submit(luma.as_slice(), width, height)
    }

    /// The texts decoded since the last call.
    #[func]
    fn take(&mut self) -> PackedStringArray {
        self.decoder
            .take()
            .iter()
            .map(|text| GString::from(text.as_str()))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    include!("../../qr/src/testing.rs");

    const ADDRESS: &str = include_str!("../fixtures/qr/address.txt");
    const SECOND: &str = include_str!("../fixtures/qr/second.txt");
    const SECOND_TEXT: &str = "Living room: café";
    const ADDRESS_TEXT: &str = "http://192.168.1.5:13337/";

    #[test]
    fn every_result_is_held_until_taken() {
        let frames = [ADDRESS, SECOND]
            .map(|modules| render(320, 320, &[code(modules, (160.0, 160.0), 6.0)]));
        let mut decoder = Decoder::default();
        let started = Instant::now();
        let waited = || {
            assert!(started.elapsed() < Duration::from_secs(60), "no result");
            thread::sleep(Duration::from_millis(2));
        };
        for i in 0..20 {
            while !decoder.submit(&frames[i % 2], 320, 320) {
                waited();
            }
        }
        while decoder.running.is_some() {
            waited();
            decoder.collect();
        }
        let expected: Vec<&str> = [ADDRESS_TEXT, SECOND_TEXT].repeat(10);
        assert_eq!(decoder.take(), expected);
    }

    #[test]
    fn one_frame_at_a_time_within_bounds() {
        let mut decoder = Decoder::default();
        for (width, height) in [(63, 64), (64, 1921), (65, 64)] {
            let length = if width == 65 { 1 } else { width * height };
            assert!(!decoder.submit(&vec![0; length], width, height));
        }
        let frame = render(1280, 720, &[code(ADDRESS, (640.0, 360.0), 8.0)]);
        assert!(decoder.submit(&frame, 1280, 720));
        assert!(!decoder.submit(&frame, 1280, 720), "still decoding");
        let started = Instant::now();
        let mut texts = Vec::new();
        while texts.is_empty() {
            assert!(started.elapsed() < Duration::from_secs(20), "no result");
            thread::sleep(Duration::from_millis(5));
            texts = decoder.take();
        }
        assert_eq!(texts, [ADDRESS_TEXT]);
        assert!(decoder.take().is_empty());
        assert!(decoder.submit(&frame, 1280, 720));
        shutdown();
    }
}
