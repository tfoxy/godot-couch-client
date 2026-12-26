//! `CouchQr`: QR codes from 8-bit luma frames, decoded off the main thread.
use godot::prelude::*;
use rxing::{
    common::HybridBinarizer,
    qrcode::{cpp_port::QrReader, QRCodeReader},
    BarcodeFormat, BinaryBitmap, DecodeHints, Luma8LuminanceSource, RXingResultMetadataType,
    RXingResultMetadataValue, Reader,
};
use std::{
    borrow::Cow,
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{
        mpsc::{sync_channel, Receiver, TryRecvError},
        Mutex,
    },
    thread::{self, JoinHandle},
};

const MIN_SIDE: usize = 64;
const MAX_SIDE: usize = 1920;
const MAX_TEXT_BYTES: usize = 2048;
/// A wider frame is scaled down to this width before it is read.
const READ_WIDTH: usize = 1024;
/// The unsharp mask: the deviation of its Gaussian blur and how much of the detail it adds.
const SHARPEN_SIGMA: f32 = 2.0;
const SHARPEN_AMOUNT: f32 = 2.0;

// A decode is short and owns its frame. Keep the handle until it ends so library teardown
// cannot unload code still in use.
static THREADS: Mutex<Vec<JoinHandle<()>>> = Mutex::new(Vec::new());

pub(super) fn shutdown() {
    let mut threads = THREADS.lock().unwrap_or_else(|e| e.into_inner());
    for handle in threads.drain(..) {
        let _ = handle.join();
    }
}

fn fits(length: usize, width: usize, height: usize) -> bool {
    let side = MIN_SIDE..=MAX_SIDE;
    side.contains(&width) && side.contains(&height) && length == width * height
}

/// For each of `to` pixels along one axis, the source pixels it covers and by how much, in
/// `1 / to` of a source pixel. The weights of one pixel add up to `from`.
fn spans(from: usize, to: usize) -> Vec<Vec<(usize, u32)>> {
    (0..to)
        .map(|o| {
            let (start, end) = (o * from, (o + 1) * from);
            (start / to..=(end - 1) / to)
                .map(|i| (i, (end.min((i + 1) * to) - start.max(i * to)) as u32))
                .collect()
        })
        .collect()
}

/// Area averaging: each pixel is the mean of the source area that it covers.
fn scaled_down(luma: &[u8], width: usize, height: usize, to_width: usize) -> (Vec<u8>, usize) {
    let to_height = (height * to_width + width / 2) / width;
    let columns = spans(width, to_width);
    let narrowed: Vec<u32> = luma
        .chunks_exact(width)
        .flat_map(|row| {
            columns
                .iter()
                .map(move |span| span.iter().map(|&(x, w)| u32::from(row[x]) * w).sum())
        })
        .collect();
    let area = (width * height) as u32;
    let out = spans(height, to_height)
        .iter()
        .flat_map(|span| {
            let narrowed = &narrowed;
            (0..to_width).map(move |x| {
                let sum: u32 = span
                    .iter()
                    .map(|&(y, w)| narrowed[y * to_width + x] * w)
                    .sum();
                ((sum + area / 2) / area) as u8
            })
        })
        .collect();
    (out, to_height)
}

/// A code on a glowing screen: its light modules spread into its dark ones.
fn darkened(frame: &[u8], _: usize, _: usize) -> Vec<u8> {
    let table: [u8; 256] =
        std::array::from_fn(|v| (255.0 * (v as f64 / 255.0).powf(2.5)).round() as u8);
    frame.iter().map(|&v| table[usize::from(v)]).collect()
}

/// An unsharp mask, for a frame that is out of focus. Edge pixels repeat outwards.
fn sharpened(frame: &[u8], width: usize, height: usize) -> Vec<u8> {
    let radius = (3.0 * SHARPEN_SIGMA).ceil() as isize;
    let mut kernel: Vec<f32> = (-radius..=radius)
        .map(|d| (-((d * d) as f32) / (2.0 * SHARPEN_SIGMA * SHARPEN_SIGMA)).exp())
        .collect();
    let total: f32 = kernel.iter().sum();
    kernel.iter_mut().for_each(|k| *k /= total);
    let blur_at = |at: usize, length: usize, value: &dyn Fn(usize) -> f32| -> f32 {
        kernel
            .iter()
            .zip(-radius..)
            .map(|(k, d)| k * value(at.saturating_add_signed(d).min(length - 1)))
            .sum()
    };
    let across: Vec<f32> = (0..frame.len())
        .map(|i| {
            let row = i - i % width;
            blur_at(i % width, width, &|x| f32::from(frame[row + x]))
        })
        .collect();
    (0..frame.len())
        .map(|i| {
            let x = i % width;
            let blurred = blur_at(i / width, height, &|y| across[y * width + x]);
            let value = f32::from(frame[i]);
            (value + SHARPEN_AMOUNT * (value - blurred)).round() as u8
        })
        .collect()
}

fn plain(frame: &[u8], _: usize, _: usize) -> Vec<u8> {
    frame.to_vec()
}

type Image = BinaryBitmap<HybridBinarizer<Luma8LuminanceSource>>;

fn image(frame: Vec<u8>, width: usize, height: usize) -> Option<Image> {
    let source = Luma8LuminanceSource::new(frame, width as u32, height as u32).ok()?;
    Some(BinaryBitmap::new(HybridBinarizer::new(source)))
}

fn hints() -> DecodeHints {
    DecodeHints {
        TryHarder: Some(true),
        PossibleFormats: Some([BarcodeFormat::QR_CODE].into()),
        // Byte data without a declared character set is read as UTF-8, not guessed.
        CharacterSet: Some("UTF-8".into()),
        ..Default::default()
    }
}

/// The payload that the first of rxing's two QR readers finds. It keeps the payload's bytes.
fn read_first(image: &mut Image) -> Option<Vec<u8>> {
    let result = QrReader.decode_with_hints(image, &hints()).ok()?;
    Some(result.getRawBytes().to_vec())
}

/// The second reader keeps only the byte mode bytes beside the text that it made of the
/// payload. Bytes that are not UTF-8 stand for the payload, so that it is refused.
fn read_second(image: &mut Image) -> Option<Vec<u8>> {
    let result = QRCodeReader.decode_with_hints(image, &hints()).ok()?;
    if let Some(RXingResultMetadataValue::ByteSegments(segments)) = result
        .getRXingResultMetadata()
        .get(&RXingResultMetadataType::BYTE_SEGMENTS)
    {
        if let Some(bytes) = segments.iter().find(|s| std::str::from_utf8(s).is_err()) {
            return Some(bytes.clone());
        }
    }
    Some(result.getText().as_bytes().to_vec())
}

/// A panic inside rxing counts as nothing read.
fn guarded<T>(read: impl FnOnce() -> Option<T>) -> Option<T> {
    catch_unwind(AssertUnwindSafe(read)).ok().flatten()
}

/// The text of a code in a frame of `width * height` luma bytes, which is tried darkened,
/// sharpened and as it is. A refused payload lets the next reader or view try.
fn decode(luma: &[u8], width: usize, height: usize) -> Option<String> {
    let (frame, width, height) = if width > READ_WIDTH {
        let (frame, height) = scaled_down(luma, width, height, READ_WIDTH);
        (Cow::Owned(frame), READ_WIDTH, height)
    } else {
        (Cow::Borrowed(luma), width, height)
    };
    [darkened, sharpened, plain].iter().find_map(|view| {
        guarded(|| {
            let mut image = image(view(&frame, width, height), width, height)?;
            read_first(&mut image)
                .and_then(text)
                .or_else(|| read_second(&mut image).and_then(text))
        })
    })
}

fn text(payload: Vec<u8>) -> Option<String> {
    // Godot's strings end at a zero byte.
    if payload.len() > MAX_TEXT_BYTES || payload.contains(&0) {
        return None;
    }
    String::from_utf8(payload).ok()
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

    const ADDRESS: &str = include_str!("../fixtures/qr/address.txt");
    const SECOND: &str = include_str!("../fixtures/qr/second.txt");
    const BINARY: &str = include_str!("../fixtures/qr/binary.txt");
    const LONG: &str = include_str!("../fixtures/qr/long.txt");
    const VERSION_10: &str = include_str!("../fixtures/qr/version10.txt");
    const NUL: &str = include_str!("../fixtures/qr/nul.txt");
    /// Cut from a phone camera's photo of a code on another phone's screen.
    const SCREEN: &[u8] = include_bytes!("../fixtures/qr/screen.pgm");
    const SCREEN_HEADER: &[u8] = b"P5\n320 320\n255\n";
    const SCREEN_PX_PER_MODULE: f64 = 4.5;
    const SCREEN_TEXT: &str = "http://192.168.0.1/";
    const ADDRESS_TEXT: &str = "http://192.168.1.5:13337/";
    const SECOND_TEXT: &str = "Living room: café";

    #[derive(Clone, Copy)]
    struct Code {
        modules: &'static str,
        centre: (f64, f64),
        scale: f64,
        degrees: f64,
        /// Foreshortening per module along each axis of the code.
        tilt: (f64, f64),
    }

    fn code(modules: &'static str, centre: (f64, f64), scale: f64) -> Code {
        Code {
            modules,
            centre,
            scale,
            degrees: 0.0,
            tilt: (0.0, 0.0),
        }
    }

    /// Renders the codes on a light frame, sampling each pixel 3x3.
    fn render(width: usize, height: usize, codes: &[Code]) -> Vec<u8> {
        let mut frame = vec![220u8; width * height];
        for code in codes {
            let rows: Vec<&[u8]> = code.modules.lines().map(str::as_bytes).collect();
            let half = rows.len() as f64 / 2.0;
            let (sin, cos) = code.degrees.to_radians().sin_cos();
            for y in 0..height {
                for x in 0..width {
                    let mut dark = 0;
                    for sample in 0..9 {
                        let px = x as f64 + (f64::from(sample % 3) + 0.5) / 3.0 - code.centre.0;
                        let py = y as f64 + (f64::from(sample / 3) + 0.5) / 3.0 - code.centre.1;
                        let u = (px * cos + py * sin) / code.scale;
                        let v = (py * cos - px * sin) / code.scale;
                        let depth = 1.0 - code.tilt.0 * u - code.tilt.1 * v;
                        let (column, row) = (u / depth + half, v / depth + half);
                        if column >= 0.0
                            && row >= 0.0
                            && rows.get(row as usize).and_then(|r| r.get(column as usize))
                                == Some(&b'1')
                        {
                            dark += 1;
                        }
                    }
                    if dark > 0 {
                        frame[y * width + x] = 220 - (190 * dark / 9) as u8;
                    }
                }
            }
        }
        frame
    }

    fn blur(frame: &[u8], width: usize, height: usize, radius: usize) -> Vec<u8> {
        (0..width * height)
            .map(|i| {
                let (x, y) = (i % width, i / width);
                let (mut sum, mut count) = (0u32, 0u32);
                for yy in y.saturating_sub(radius)..(y + radius + 1).min(height) {
                    for xx in x.saturating_sub(radius)..(x + radius + 1).min(width) {
                        sum += u32::from(frame[yy * width + xx]);
                        count += 1;
                    }
                }
                (sum / count) as u8
            })
            .collect()
    }

    fn one(change: impl FnOnce(&mut Code)) -> Vec<u8> {
        let mut shown = code(ADDRESS, (160.0, 160.0), 6.0);
        change(&mut shown);
        render(320, 320, &[shown])
    }

    #[test]
    fn upright_rotated_tilted_small_and_blurred() {
        for (name, frame) in [
            ("upright", one(|_| {})),
            ("rotated 90", one(|c| c.degrees = 90.0)),
            ("rotated 30", one(|c| c.degrees = 30.0)),
            ("perspective", one(|c| c.tilt = (0.006, 0.004))),
            ("3 px per module", one(|c| c.scale = 3.0)),
            ("blurred", blur(&one(|_| {}), 320, 320, 2)),
        ] {
            assert_eq!(
                decode(&frame, 320, 320).as_deref(),
                Some(ADDRESS_TEXT),
                "{name}"
            );
        }
    }

    // Version 10, 57 modules a side: about the largest code that a screen shows.
    #[test]
    fn fifty_seven_modules_at_4_px() {
        assert_eq!(VERSION_10.lines().count(), 57);
        let frame = render(320, 320, &[code(VERSION_10, (160.0, 160.0), 4.0)]);
        assert_eq!(decode(&frame, 320, 320).as_deref(), Some(ADDRESS_TEXT));
    }

    #[test]
    fn one_of_two_codes_in_a_frame() {
        let frame = render(
            640,
            360,
            &[
                code(ADDRESS, (170.0, 180.0), 5.0),
                code(SECOND, (470.0, 180.0), 5.0),
            ],
        );
        let read = decode(&frame, 640, 360).expect("a text");
        assert!(
            [SECOND_TEXT, ADDRESS_TEXT].contains(&read.as_str()),
            "{read}"
        );
    }

    #[test]
    fn a_refused_payload_does_not_end_the_search() {
        for (name, refused) in [("zero byte", NUL), ("binary", BINARY)] {
            for (side, [left, right]) in
                [("left", [refused, ADDRESS]), ("right", [ADDRESS, refused])]
            {
                let frame = render(
                    640,
                    360,
                    &[
                        code(left, (170.0, 180.0), 5.0),
                        code(right, (470.0, 180.0), 5.0),
                    ],
                );
                assert_eq!(
                    decode(&frame, 640, 360).as_deref(),
                    Some(ADDRESS_TEXT),
                    "{name} on the {side}"
                );
            }
        }
    }

    #[test]
    fn only_bounded_utf8_is_reported() {
        for (name, modules) in [("binary", BINARY), ("long", LONG), ("zero byte", NUL)] {
            let frame = render(800, 800, &[code(modules, (400.0, 400.0), 4.0)]);
            let payload = read_first(&mut image(frame.clone(), 800, 800).unwrap());
            assert!(
                payload.is_some(),
                "{name}: the fixture itself must be readable"
            );
            assert_eq!(decode(&frame, 800, 800), None, "{name}");
        }
    }

    // The second reader only sees the frames that the first one misses.
    #[test]
    fn both_readers_report_the_same_texts() {
        for (modules, expected) in [
            (ADDRESS, Some(ADDRESS_TEXT)),
            (SECOND, Some(SECOND_TEXT)),
            (BINARY, None),
            (LONG, None),
            (NUL, None),
        ] {
            let frame = render(800, 800, &[code(modules, (400.0, 400.0), 4.0)]);
            for reader in [read_first, read_second] {
                let payload = reader(&mut image(frame.clone(), 800, 800).unwrap());
                assert_eq!(payload.and_then(text).as_deref(), expected);
            }
        }
    }

    #[test]
    fn a_wide_frame_is_area_averaged() {
        // Three source pixels make two: each takes one whole and half of the middle one.
        let (out, height) = scaled_down(&[0, 90, 240, 0, 90, 240], 3, 2, 2);
        assert_eq!((out, height), (vec![30, 190], 1));
        let flat = scaled_down(&vec![201; 1920 * 1080], 1920, 1080, 1024);
        assert_eq!(flat.1, 576);
        assert!(flat.0.iter().all(|&v| v == 201));
    }

    #[test]
    fn a_panic_reads_nothing() {
        assert_eq!(
            guarded(|| -> Option<()> { panic!("inside a decode") }),
            None
        );
    }

    /// xorshift64, so that a failing frame can be made again.
    fn generator(seed: u64) -> impl FnMut() -> u64 {
        let mut state = seed;
        move || {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            state
        }
    }

    #[test]
    fn random_frames_decode_to_nothing() {
        let mut random = generator(0x9e37_79b9_7f4a_7c15);
        for seed in 0..1000 {
            let width = 64 + (random() % 65) as usize;
            let height = 64 + (random() % 65) as usize;
            let frame: Vec<u8> = (0..width * height).map(|_| random() as u8).collect();
            assert_eq!(decode(&frame, width, height), None, "frame {seed}");
        }
    }

    fn gaussian_blur(frame: &[u8], width: usize, height: usize, sigma: f64) -> Vec<u8> {
        let radius = (3.0 * sigma).ceil() as isize;
        let weights: Vec<f64> = (-radius..=radius)
            .map(|d| (-((d * d) as f64) / (2.0 * sigma * sigma)).exp())
            .collect();
        let total: f64 = weights.iter().sum();
        let pass = |from: &[u8], step: (usize, usize)| -> Vec<u8> {
            (0..width * height)
                .map(|i| {
                    let (x, y) = (i % width, i / width);
                    let sum: f64 = weights
                        .iter()
                        .zip(-radius..)
                        .map(|(w, d)| {
                            let xx = x.saturating_add_signed(d * step.0 as isize);
                            let yy = y.saturating_add_signed(d * step.1 as isize);
                            w * f64::from(from[yy.min(height - 1) * width + xx.min(width - 1)])
                        })
                        .sum();
                    (sum / total).round() as u8
                })
                .collect()
        };
        pass(&pass(frame, (1, 0)), (0, 1))
    }

    /// The screen photo, turned and resized, in the middle of a dark 1280x720 frame.
    fn pasted(degrees: f64, px_per_module: f64) -> Vec<u8> {
        let photo = SCREEN.strip_prefix(SCREEN_HEADER).expect("320x320 PGM");
        assert_eq!(photo.len(), 320 * 320);
        let scale = px_per_module / SCREEN_PX_PER_MODULE;
        let (sin, cos) = degrees.to_radians().sin_cos();
        let sample = |x: f64, y: f64| {
            if !(0.0..320.0).contains(&x) || !(0.0..320.0).contains(&y) {
                return 20.0;
            }
            let (x, y) = ((x - 0.5).max(0.0), (y - 0.5).max(0.0));
            let (left, top) = (x as usize, y as usize);
            let (right, bottom) = ((left + 1).min(319), (top + 1).min(319));
            let (fx, fy) = (x - left as f64, y - top as f64);
            let at = |x: usize, y: usize| f64::from(photo[y * 320 + x]);
            let upper = at(left, top) * (1.0 - fx) + at(right, top) * fx;
            let lower = at(left, bottom) * (1.0 - fx) + at(right, bottom) * fx;
            upper * (1.0 - fy) + lower * fy
        };
        (0..1280 * 720)
            .map(|i| {
                let mut sum = 0.0;
                for part in 0..9 {
                    let px = (i % 1280) as f64 + (f64::from(part % 3) + 0.5) / 3.0 - 640.0;
                    let py = (i / 1280) as f64 + (f64::from(part / 3) + 0.5) / 3.0 - 360.0;
                    sum += sample(
                        (px * cos + py * sin) / scale + 160.0,
                        (py * cos - px * sin) / scale + 160.0,
                    );
                }
                (sum / 9.0).round() as u8
            })
            .collect()
    }

    #[test]
    fn a_photographed_screen_code() {
        let frame = pasted(0.0, SCREEN_PX_PER_MODULE);
        assert_eq!(decode(&frame, 1280, 720).as_deref(), Some(SCREEN_TEXT));
    }

    // Sizes are in pixels of the 1280x720 frame: the reading scale is 0.8 of them.
    #[test]
    fn altered_copies_of_the_photo() {
        const COPIES: usize = 120;
        let mut random = generator(0x51c2_47a9_0d3e_b815);
        let mut read_count = 0;
        let mut times = Vec::new();
        for _ in 0..COPIES {
            let mut unit = || (random() % 10_001) as f64 / 10_000.0;
            let degrees = unit() * 90.0 - 45.0;
            let px = 2.5 + unit() * 4.5;
            let sigma = unit() * 1.2;
            let noise = (unit() * 12.0).round() as u64;
            let mut frame = gaussian_blur(&pasted(degrees, px), 1280, 720, sigma.max(0.01));
            for v in &mut frame {
                let change = (random() % (2 * noise + 1)) as i64 - noise as i64;
                *v = (i64::from(*v) + change).clamp(0, 255) as u8;
            }
            let started = Instant::now();
            let text = decode(&frame, 1280, 720);
            times.push(started.elapsed().as_secs_f64() * 1000.0);
            match text.as_deref() {
                Some(SCREEN_TEXT) => read_count += 1,
                Some(other) => panic!("a wrong text: {other}"),
                None => println!(
                    "not read: {degrees:.1} degrees, {px:.2} px, blur {sigma:.2}, noise {noise}"
                ),
            }
        }
        times.sort_by(f64::total_cmp);
        println!(
            "altered screen photo: read {read_count} of {COPIES}, median {:.1} ms, longest {:.1} ms",
            times[COPIES / 2],
            times[COPIES - 1]
        );
        assert!(read_count * 100 >= COPIES * 85, "{read_count} of {COPIES}");
    }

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

    /// `cargo test --release decode_time -- --ignored --nocapture`, on a quiet machine.
    #[test]
    #[ignore = "a measurement"]
    fn decode_time() {
        let mut shown = code(ADDRESS, (640.0, 360.0), 8.0);
        shown.degrees = 7.0;
        let frame = render(1280, 720, &[shown]);
        // Time on the processor for this thread, in nanoseconds (Linux).
        let processor = || {
            std::fs::read_to_string("/proc/thread-self/schedstat")
                .ok()
                .and_then(|s| s.split(' ').next()?.parse::<u64>().ok())
                .unwrap_or(0)
        };
        let (mut wall, mut cpu) = (Vec::new(), Vec::new());
        for _ in 0..101 {
            let (started, before) = (Instant::now(), processor());
            assert_eq!(decode(&frame, 1280, 720).as_deref(), Some(ADDRESS_TEXT));
            wall.push(started.elapsed().as_secs_f64() * 1000.0);
            // The counter advances at scheduler events.
            thread::yield_now();
            cpu.push((processor() - before) as f64 / 1e6);
        }
        wall.sort_by(f64::total_cmp);
        cpu.sort_by(f64::total_cmp);
        println!(
            "1280x720 decode, median of 101: wall {:.2} ms, processor {:.2} ms",
            wall[50], cpu[50]
        );
        // Without a code every view is tried. Noise gives the readers the most to look at.
        let mut random = generator(0x2545_f491_4f6c_dd1d);
        let noise = |length: usize, random: &mut dyn FnMut() -> u64| -> Vec<u8> {
            (0..length).map(|_| random() as u8).collect()
        };
        for (name, width, height, frame) in [
            ("flat", 1280, 720, vec![128; 1280 * 720]),
            ("noise", 1280, 720, noise(1280 * 720, &mut random)),
            ("noise", 1080, 1920, noise(1080 * 1920, &mut random)),
        ] {
            let mut wall: Vec<f64> = (0..11)
                .map(|_| {
                    let started = Instant::now();
                    assert_eq!(decode(&frame, width, height), None);
                    started.elapsed().as_secs_f64() * 1000.0
                })
                .collect();
            wall.sort_by(f64::total_cmp);
            println!(
                "{width}x{height} {name}, no code, median of 11: wall {:.2} ms",
                wall[5]
            );
        }
    }
}
