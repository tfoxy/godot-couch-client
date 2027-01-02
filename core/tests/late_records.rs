//! Records that arrive after their picture has been replaced.
use couch_client_core::Session;
use serde_json::{json, Value};

struct View {
    session: Session,
    now: u32,
    sequence: u32,
    active: Vec<Value>,
    ids: Vec<Value>,
    generation: u32,
    frame: u32,
    /// What the shell sends of the last record's objects, changed by a test.
    recent: fn(&mut Value),
    host_pose: fn(&str) -> Value,
}

fn has(ids: &[Value], id: &str) -> bool {
    ids.iter().any(|i| i == id)
}

impl View {
    fn new() -> Self {
        let mut v = Self {
            session: Session::new(),
            now: 0,
            sequence: 0,
            active: vec![],
            ids: vec![],
            generation: 1,
            frame: 0,
            recent: |_| (),
            host_pose: |_| json!([1, 0, 0, 1, 1, 0]),
        };
        let text = json!({"schema":1,"settings":[],"presets":[],"actions":[],"seats":[],
            "gestures":{"peek":true,"drag":true,"scroll":true}})
        .to_string();
        v.call(
            "profile_start",
            json!({"platform":"web","saved":null,"text":text}),
        );
        v
    }

    fn call(&mut self, method: &str, mut args: Value) -> Value {
        args["viewGeneration"] = 1.into();
        args["nowMs"] = self.now.into();
        let r: Value = serde_json::from_str(&self.session.call(method, &args.to_string())).unwrap();
        assert_eq!(r["ok"], true, "{method}: {r}");
        if let Some(active) = r["activeIds"].as_array() {
            self.active.clone_from(active);
        }
        r
    }

    /// The host's record for a frame, in which each card of `cards` is at x = 1.
    fn record_value(&mut self, frame: u32, cards: &[&str]) -> Value {
        self.sequence += 1;
        let objects: Vec<_> = cards
            .iter()
            .map(|id| {
                json!({"handle":format!("h{id}"),"generation":self.generation,"instanceId":id,"parent":null,
                    "group":null,"order":0,"flags":15,"bits":0,"bounds":[0,0,100,100],
                    "pose":(self.host_pose)(id),"focus":[0,0],"lift":[0,0]})
            })
            .collect();
        json!({"type":"objects","viewGeneration":1,"sequence":self.sequence,
            "frame":frame,"objects":objects})
    }

    fn record(&mut self, frame: u32, cards: &[&str]) {
        let text = self.record_value(frame, cards).to_string();
        let r = self.call("profile_route", json!({"text":text}));
        assert_eq!(r["route"], "objects");
        self.ids = r["ids"].as_array().unwrap().clone();
    }

    /// The picture that is up: each card with its item generation, at x = frame.
    fn sync_args(&mut self, frame: u32, cards: &[(&str, u32)], x: u32) -> Value {
        self.frame = frame;
        let rows = |ids: &[Value], pose: bool| -> Vec<Value> {
            cards
                .iter()
                .filter(|(id, _)| has(ids, id))
                .map(|(id, generation)| {
                    let mut row = json!({"instanceId":id,"root":format!("r{id}"),"itemGeneration":generation});
                    if pose {
                        row["pose"] = json!([1, 0, 0, 1, x, 0]);
                    }
                    row
                })
                .collect()
        };
        let mut args = json!({"picture":{"frame":frame,"sequence":frame},
            "priorRoots":rows(&self.active,false),"priorPoses":rows(&self.active,true),
            "nextRoots":rows(&self.ids,false),
            "recentRoots":rows(&self.ids,false),"recentPoses":rows(&self.ids,true)});
        (self.recent)(&mut args);
        args
    }

    fn sync(&mut self, frame: u32, cards: &[(&str, u32)]) -> Value {
        let args = self.sync_args(frame, cards, frame);
        self.call("gesture_sync", args)
    }

    fn touch(&mut self, kind: &str, y: u32) -> Value {
        self.call(
            "gesture_event",
            json!({"event":{"type":kind,"pointer":1,"device":"touch","presentation":[1280,720],
                "logical":[50,y],"at":[50,y],
                "hit":{"handle":"h1","drawn":[50,y],"mapped":[50,y],"local":[50 - self.frame as i32,y]}}}),
        )
    }

    /// Whether the host lets the player move the first card.
    fn granted(&self) -> bool {
        has(&self.active, "1")
    }
}

const CARD: [(&str, u32); 1] = [("1", 1)];

/// One card, granted by a record that was one picture late.
fn granted() -> View {
    let mut v = View::new();
    v.sync(10, &[]);
    v.sync(11, &CARD);
    v.record(10, &["1"]);
    // Nothing shows yet what the card was in picture 10.
    v.sync(11, &CARD);
    assert!(!v.granted());
    v.sync(12, &CARD);
    v.record(11, &["1"]);
    v.sync(12, &CARD);
    assert!(v.granted());
    v
}

#[test]
fn a_drag_goes_on_while_every_record_is_late() {
    let mut v = granted();
    v.touch("down", 50);
    let r = v.touch("move", 60);
    assert_eq!(r["capture"]["handle"], "h1", "{r}");
    for frame in 13..=100 {
        v.now += 16;
        v.sync(frame, &CARD);
        v.now += 5;
        v.record(frame - 1, &["1"]);
        let r = v.sync(frame, &CARD);
        assert_eq!(r["capture"]["handle"], "h1", "frame {frame}: {r}");
        for e in r["effects"].as_array().unwrap() {
            assert_ne!(e["type"], "input", "{e}");
        }
    }
    // It is drawn from its place in the present picture, not in the record's.
    let r = v.touch("move", 70);
    let rows = r["effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["type"] == "replace")
        .unwrap();
    assert_eq!(rows["frame"], 100);
    assert_eq!(rows["rows"][0]["pose"], json!([1, 0, 0, 1, 100, 0]));
}

#[test]
fn a_late_record_lasts_500_ms_from_its_receipt() {
    let mut v = granted();
    v.now += 100;
    v.sync(13, &CARD);
    v.record(12, &["1"]);
    let r = v.sync(13, &CARD);
    assert_eq!(r["nextMs"], v.now + 500);
    v.now += 499;
    v.sync(14, &CARD);
    assert!(v.granted());
    v.now += 1;
    v.sync(15, &CARD);
    assert!(!v.granted());
}

#[test]
fn a_card_that_was_another_item_then_is_refused() {
    let mut v = granted();
    v.sync(13, &[("1", 2)]);
    assert!(!v.granted());
    v.generation = 2;
    v.record(12, &["1"]);
    v.sync(13, &[("1", 2)]);
    assert!(!v.granted(), "the record is of the item before");
    // A card that was not looked for yet has no evidence, so the record waits for none.
    let mut v = granted();
    v.sync(13, &[("1", 1), ("2", 1)]);
    v.record(12, &["1", "2"]);
    v.sync(13, &[("1", 1), ("2", 1)]);
    assert!(!has(&v.active, "2") && v.granted());
    v.sync(14, &[("1", 1), ("2", 1)]);
    v.record(13, &["1", "2"]);
    v.sync(14, &[("1", 1), ("2", 1)]);
    assert!(has(&v.active, "2") && v.granted());
}

#[test]
fn a_picture_the_client_skipped_is_between_two_it_had() {
    let mut v = granted();
    v.sync(15, &CARD);
    v.record(13, &["1"]);
    let before = v.sync(15, &CARD)["nextMs"].clone();
    v.now += 50;
    v.record(14, &["1"]);
    assert_ne!(v.sync(15, &CARD)["nextMs"], before);
}

#[test]
fn eight_pictures_are_remembered_until_a_cancel() {
    for (late, cancelled, taken) in [(8, false, true), (9, false, false), (1, true, false)] {
        let mut v = granted();
        for frame in 13..=30 {
            v.sync(frame, &CARD);
        }
        if cancelled {
            v.call(
                "gesture_event",
                json!({"event":{"type":"cancel","reason":"invalidated"}}),
            );
            v.sync(30, &CARD);
        }
        v.now += 50;
        v.record(30 - late, &["1"]);
        let r = v.sync(30, &CARD);
        assert_eq!(r["nextMs"] == v.now + 500, taken, "{late} late: {r}");
    }
}

/// A second row for the same card, of another root and place.
fn twice(args: &mut Value, key: &str, at: usize) {
    let rows = args[key].as_array_mut().unwrap();
    let mut other = rows[0].clone();
    other["root"] = "other".into();
    if key == "recentPoses" {
        other["root"] = rows[0]["root"].clone();
        other["pose"] = json!([1, 0, 0, 1, 777, 0]);
    }
    rows.insert(at, other);
}

#[test]
fn an_incomplete_late_record_leaves_the_drag_as_it_was() {
    let broken: [fn(&mut Value); 9] = [
        |a| drop(a.as_object_mut().unwrap().remove("recentPoses")),
        |a| a["recentPoses"] = json!([]),
        |a| a["recentPoses"][0]["pose"] = json!([0, 0, 0, 0, 1, 0]),
        |a| a["recentPoses"][0]["itemGeneration"] = 2.into(),
        |a| a["recentPoses"][0]["root"] = "other".into(),
        |a| drop(a.as_object_mut().unwrap().remove("recentRoots")),
        |a| twice(a, "recentRoots", 1),
        |a| twice(a, "recentPoses", 0),
        |a| twice(a, "recentPoses", 1),
    ];
    for (n, recent) in broken.into_iter().enumerate() {
        let mut v = granted();
        v.touch("down", 50);
        v.touch("move", 60);
        let end = v.sync(13, &CARD)["nextMs"].clone();
        v.now += 100;
        v.record(12, &["1"]);
        v.recent = recent;
        let r = v.sync(13, &CARD);
        assert_eq!(r["capture"]["handle"], "h1", "case {n}: {r}");
        assert_eq!(r["nextMs"], end, "case {n}");
        assert!(
            r["effects"]
                .as_array()
                .unwrap()
                .iter()
                .all(|e| e["type"] != "input"),
            "case {n}: {r}"
        );
        // Nothing of it was kept: a good record for the same picture still counts.
        v.recent = |_| ();
        v.record(12, &["1"]);
        assert_eq!(v.sync(13, &CARD)["nextMs"], v.now + 500, "case {n}");
    }
}

#[test]
fn a_late_empty_record_needs_the_shells_evidence_too() {
    for old in [false, true] {
        let mut v = granted();
        v.sync(13, &CARD);
        if old {
            v.recent = |a| {
                let a = a.as_object_mut().unwrap();
                a.remove("recentRoots");
                a.remove("recentPoses");
            };
        }
        v.record(12, &[]);
        v.sync(13, &CARD);
        assert_eq!(v.granted(), old);
    }
}

#[test]
fn the_picture_that_is_up_during_a_cancel_still_counts() {
    let mut v = granted();
    let cancel = json!({"event":{"type":"cancel","reason":"invalidated"}});
    v.call("gesture_event", cancel);
    v.record(12, &["1"]);
    v.sync(12, &CARD);
    assert!(v.granted());
    v.sync(13, &CARD);
    v.touch("down", 50);
    v.touch("move", 60);
    v.now += 240;
    v.record(12, &["1"]);
    assert_eq!(v.sync(13, &CARD)["nextMs"], v.now + 500);
    v.now += 300;
    assert_eq!(v.sync(13, &CARD)["capture"]["handle"], "h1");
}

#[test]
fn a_record_of_another_card_takes_nothing_from_the_dragged_one() {
    let both = [("1", 1), ("2", 1)];
    let mut v = granted();
    v.touch("down", 50);
    v.touch("move", 60);
    v.now += 100;
    v.sync(13, &both);
    // Nothing tells what the second card was in picture 12, so this one is discarded.
    v.record(12, &["2"]);
    v.sync(13, &both);
    v.now += 150;
    v.sync(14, &both);
    v.record(13, &["1"]);
    v.sync(14, &both);
    v.now += 300;
    let r = v.sync(14, &both);
    assert_eq!(r["capture"]["handle"], "h1", "{r}");
}

#[test]
fn nor_from_the_pictures_after_it() {
    let both = [("1", 1), ("2", 1)];
    let mut v = granted();
    v.touch("down", 50);
    v.touch("move", 60);
    v.now += 100;
    v.sync(13, &both);
    v.record(12, &["2"]);
    v.sync(13, &both);
    v.sync(14, &both);
    v.sync(15, &both);
    v.now += 150;
    v.record(14, &["1"]);
    assert_eq!(v.sync(15, &both)["nextMs"], v.now + 500);
    v.now += 300;
    let r = v.sync(15, &both);
    assert_eq!(r["capture"]["handle"], "h1", "{r}");
}

#[test]
fn a_touch_that_the_system_takes_away_forgets_the_pictures() {
    let mut v = granted();
    v.touch("down", 50);
    v.touch("move", 60);
    v.now += 100;
    v.sync(13, &CARD);
    let lost = json!({"event":{"type":"up","pointer":1,"device":"touch","presentation":[1280,720],
        "logical":[50,60],"at":null,"hit":null}});
    v.call("gesture_event", lost);
    v.now += 100;
    v.record(12, &["1"]);
    v.sync(13, &CARD);
    v.now += 300;
    v.sync(13, &CARD);
    assert!(!v.granted(), "no longer than the grant from before");
}

// Deliver the same original records and receiver evidence to both sessions.
// The small replies are assertions about an otherwise effect-free full reply.
struct Pair {
    full: View,
    small: View,
    last_objects: Value,
    last_poses: Value,
    routes: usize,
    pictures: usize,
}

impl Pair {
    fn new() -> Self {
        Self {
            full: View::new(),
            small: View::new(),
            last_objects: Value::Null,
            last_poses: Value::Null,
            routes: 0,
            pictures: 0,
        }
    }

    fn poses(&mut self, host: fn(&str) -> Value, receiver: fn(&mut Value)) {
        self.full.host_pose = host;
        self.small.host_pose = host;
        self.full.recent = receiver;
        self.small.recent = receiver;
    }

    fn time(&mut self, now: u32) {
        self.full.now = now;
        self.small.now = now;
    }

    fn record(&mut self, frame: u32, cards: &[&str]) -> Value {
        let record = self.full.record_value(frame, cards);
        self.small.sequence = self.full.sequence;
        let args = json!({"text":record.to_string()});
        let expected = self.full.call("profile_route", args.clone());
        let mut taken = false;
        if self.last_objects == record["objects"] {
            let reply = self.small.call(
                "profile_same",
                json!({"frame":frame,"sequence":record["sequence"]}),
            );
            match reply["route"].as_str().unwrap() {
                "same" => {
                    assert_eq!(expected["route"], "objects");
                    self.routes += 1;
                    taken = true;
                }
                "ignored" => {
                    assert_eq!(expected["route"], "ignored");
                    taken = true;
                }
                "full" => (),
                _ => panic!("{reply}"),
            }
        }
        if !taken {
            assert_eq!(self.small.call("profile_route", args), expected);
            self.last_objects = if expected["route"] == "objects" {
                record["objects"].clone()
            } else {
                Value::Null
            };
        }
        if let Some(ids) = expected["ids"].as_array() {
            self.full.ids.clone_from(ids);
            self.small.ids.clone_from(ids);
        }
        expected
    }

    fn sync(&mut self, frame: u32, cards: &[(&str, u32)], x: u32, force_full: bool) -> Value {
        let args = self.full.sync_args(frame, cards, x);
        let small = self.small.sync_args(frame, cards, x);
        assert_eq!(small, args);
        let expected = self.full.call("gesture_sync", args.clone());
        if !force_full
            && self.last_poses == args["priorPoses"]
            && args["priorPoses"] == args["recentPoses"]
        {
            let reply = self
                .small
                .call("gesture_same", json!({"picture":args["picture"]}));
            if reply["taken"] == true {
                self.pictures += 1;
                assert_eq!(expected["effects"], json!([]));
                assert_eq!(expected["capture"], Value::Null);
                assert_eq!(expected["activeIds"], json!(self.small.active));
                return expected;
            }
        }
        assert_eq!(
            self.small.call("gesture_sync", args.clone()).to_string(),
            expected.to_string()
        );
        self.last_poses = args["recentPoses"].clone();
        expected
    }

    fn event(&mut self, event: Value) -> Value {
        let args = json!({"event":event});
        let expected = self.full.call("gesture_event", args.clone());
        assert_eq!(
            self.small.call("gesture_event", args).to_string(),
            expected.to_string()
        );
        if event["type"] == "cancel" {
            self.last_objects = Value::Null;
            self.last_poses = Value::Null;
        }
        expected
    }
}

#[test]
fn same_pictures_keep_exactly_eight_late_pictures_and_receipt_deadline() {
    for late in [8, 9] {
        let mut pair = Pair::new();
        pair.record(10, &["1"]);
        pair.sync(10, &CARD, 1, false);
        for frame in 11..=30 {
            pair.sync(frame, &CARD, 1, false);
        }
        assert_eq!(pair.pictures, 20);
        pair.time(100);
        pair.record(30 - late, &["1"]);
        assert_eq!(pair.routes, 1);
        let reply = pair.sync(30, &CARD, 1, false);
        assert_eq!(reply["nextMs"], if late == 8 { 600 } else { 500 });
        let deadline = reply["nextMs"].as_u64().unwrap() as u32;
        pair.time(deadline - 1);
        pair.sync(31, &CARD, 1, false);
        pair.time(deadline);
        // A record at the deadline must go through the full expiry, even ahead.
        pair.record(40, &["1"]);
        assert_eq!(pair.routes, 1);
        assert_eq!(pair.sync(31, &CARD, 1, false)["activeIds"], json!([]));
    }
}

#[test]
fn acceptance_rate_uses_picture_time_even_when_arrivals_are_earlier() {
    for boundary in [1009, 1010] {
        let mut pair = Pair::new();
        for n in 0..60 {
            pair.time(n * 16);
            pair.record(n + 1, &["1"]);
            pair.time(n * 16 + 10);
            pair.sync(n + 1, &CARD, 1, false);
        }
        assert_eq!(pair.routes, 59);
        // The 61st arrival is ignored until the first arrival is a second
        // old, independently of the later acceptance at picture time.
        pair.time(990);
        assert_eq!(pair.record(61, &["1"])["route"], "ignored");
        pair.time(1000);
        pair.record(61, &["1"]);
        pair.time(boundary);
        let reply = pair.sync(61, &CARD, 1, false);
        assert_eq!(reply["nextMs"], if boundary == 1009 { 1444 } else { 1500 });
        pair.time(1200);
        assert_eq!(
            pair.event(json!({"type":"tick"}))["nextMs"],
            reply["nextMs"]
        );
    }
}

#[test]
fn same_calls_preserve_later_replies_across_mixed_events() {
    for seed in [17u32, 923, 50231] {
        let mut rng = seed;
        let mut pair = Pair::new();
        pair.poses(
            |_| json!([0.7901507, -0.12514758, 0.12514758, 0.7901507, 1, 0]),
            |args| {
                for key in ["priorPoses", "recentPoses"] {
                    for row in args[key].as_array_mut().unwrap() {
                        row["pose"] = json!([
                            0.7901507019996643,
                            -0.12514758110046387,
                            0.12514758110046387,
                            0.7901507019996643,
                            row["pose"][4],
                            0
                        ]);
                    }
                }
            },
        );
        let mut frame = 10u32;
        let mut now = 0;
        let mut x = 1;
        for _ in 0..600 {
            rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
            now += (rng >> 16) % 25;
            pair.time(now);
            match rng % 24 {
                0 => {
                    pair.event(json!({"type":"cancel","reason":"invalidated"}));
                }
                1 => {
                    pair.event(json!({"type":"down","pointer":1,"device":"touch","logical":[10.1529828,6.6500312],"at":[10.1529828,6.6500312],"hit":{"handle":"h1","local":[10,10],"mapped":[10.1529828,6.6500312],"drawn":[10.1529828,6.6500312]}}));
                }
                2 => {
                    pair.event(json!({"type":"up","pointer":1,"device":"touch","at":null,"logical":null,"hit":null}));
                }
                3 => {
                    pair.event(json!({"type":"tick"}));
                }
                4 => {
                    x = if x == 1 { 2 } else { 1 };
                }
                5..=8 => {
                    pair.record(frame + 1, &["1"]);
                }
                9..=13 => {
                    pair.record(frame.saturating_sub((rng >> 24) % 10), &["1"]);
                }
                _ => {
                    frame += 1;
                }
            }
            pair.sync(frame, &CARD, x, rng % 24 == 3);
        }
        assert!(
            pair.routes > 10 && pair.pictures > 10,
            "seed {seed}: {} routes, {} pictures",
            pair.routes,
            pair.pictures
        );
        pair.time(now + 500);
        let reply = pair.sync(frame + 1, &CARD, x, false);
        assert_eq!(reply["nextMs"], Value::Null);
    }
}

// A stationary binary32 pose may have a different spelling in the host and receiver.
#[test]
fn exact_and_late_records_keep_the_host_pose_spelling() {
    let mut pair = Pair::new();
    pair.poses(
        |id| {
            if id == "1" {
                json!([0.7901507, -0.12514758, 0.12514758, 0.7901507, 426, 1098])
            } else {
                json!([0.7956175, -0.083622776, 0.083622776, 0.7956175, 595, 1066])
            }
        },
        |args| {
            for key in ["priorPoses", "recentPoses"] {
                for row in args[key].as_array_mut().unwrap() {
                    row["pose"] = if row["instanceId"] == "1" {
                        json!([
                            0.7901507019996643,
                            -0.12514758110046387,
                            0.12514758110046387,
                            0.7901507019996643,
                            426,
                            1098
                        ])
                    } else {
                        json!([
                            0.7956175208091736,
                            -0.0836227759718895,
                            0.0836227759718895,
                            0.7956175208091736,
                            595,
                            1066
                        ])
                    };
                }
            }
        },
    );
    let cards = [("1", 1), ("2", 1)];
    pair.record(7, &["1", "2"]);
    pair.sync(7, &cards, 1, false);
    for n in 1..=59 {
        let frame = 7 + n;
        pair.time(n * 17);
        if n % 2 != 0 {
            assert_eq!(pair.sync(frame, &cards, 1, false)["effects"], json!([]));
        }
        pair.record(frame - n % 2, &["1", "2"]);
        assert_eq!(pair.sync(frame, &cards, 1, false)["effects"], json!([]));
    }
    assert_eq!(pair.routes, 59);
    assert_eq!(pair.pictures, 89);
}

fn contact(kind: &str, pointer: u32) -> Value {
    json!({"type":kind,"pointer":pointer,"device":"touch","logical":[10,10],"at":[10,10],
        "hit":{"handle":"h1","local":[9,10],"mapped":[10,10],"drawn":[10,10]}})
}

// Released aliases must still swallow trailing events, and a settled focus must
// survive the refresh just as it does on the full path.
#[test]
fn idle_refresh_resumes_after_contacts_and_settled_focus() {
    for prior in ["control", "lost", "scroll", "focus", "oneTap"] {
        let mut pair = Pair::new();
        if prior == "oneTap" {
            let args = json!({"values":{},"gestures":{"oneTapActs":true,"releaseClearsFocus":true,
                "returnsCanceled":false,"peekLift":1,"dragLift":2}});
            assert_eq!(
                pair.full.call("host_settings", args.clone()),
                pair.small.call("host_settings", args)
            );
        }
        pair.record(7, &["1"]);
        pair.sync(7, &CARD, 1, true);
        pair.time(1);
        if prior != "control" {
            pair.event(contact("down", 1));
        }
        match prior {
            "lost" => {
                pair.event(json!({"type":"cancel","reason":"pointerLost"}));
            }
            "scroll" => {
                pair.event(contact("down", 2));
                pair.event(contact("up", 1));
            }
            "focus" | "oneTap" => {
                let reply = pair.event(contact("up", 1));
                let mut count = 0;
                for effect in reply["effects"].as_array().unwrap() {
                    if effect["type"] == "input" {
                        count += 1;
                        pair.event(
                            json!({"type":"sent","token":effect["token"],"requestId":count}),
                        );
                        pair.event(
                            json!({"type":"result","requestId":count,"hostFrame":7,"outcome":"ok"}),
                        );
                    }
                }
                assert!(count > 0);
                assert_eq!(
                    pair.sync(8, &CARD, 1, true)["settled"]
                        .as_array()
                        .unwrap()
                        .len(),
                    count
                );
            }
            _ => (),
        }
        pair.time(2);
        pair.last_objects = Value::Null; // Force the first fresh grant through the full route.
        pair.record(8, &["1"]);
        pair.sync(8, &CARD, 1, true);
        for n in 1..=60 {
            pair.time(2 + n * 17);
            pair.record(8 + n, &["1"]);
            pair.sync(8 + n, &CARD, 1, false);
        }
        assert_eq!(pair.routes, 60, "{prior}");
        assert_eq!(pair.pictures, 60, "{prior}");
        if prior == "lost" || prior == "scroll" {
            assert_eq!(pair.event(contact("move", 1))["consumed"], true);
            assert_eq!(pair.event(contact("up", 1))["consumed"], true);
        }
        pair.event(contact("down", 3));
        pair.time(1122);
        pair.event(json!({"type":"tick"}));
        pair.event(contact("up", 3));
    }
}

#[test]
fn exact_refresh_restores_the_host_sign_of_zero_after_reflow() {
    let mut pair = Pair::new();
    pair.poses(
        |_| json!([-0.0, 1, -1, 0, 80, 20]),
        |args| {
            for key in ["priorPoses", "recentPoses"] {
                for row in args[key].as_array_mut().unwrap() {
                    row["pose"] = json!([0.0, 1, -1, 0, 80, 20]);
                }
            }
        },
    );
    pair.record(7, &["1"]);
    pair.sync(7, &CARD, 1, true);
    pair.time(1);
    pair.sync(8, &CARD, 1, true);
    pair.time(2);
    pair.record(8, &["1"]);
    assert_eq!(pair.routes, 1);
    pair.sync(8, &CARD, 1, false);
    pair.time(3);
    pair.event(
        json!({"type":"down","pointer":1,"device":"touch","logical":[75,25],"at":[75,25],
        "hit":{"handle":"h1","local":[5,5],"mapped":[75,25],"drawn":[75,25]}}),
    );
    pair.time(103);
    let reply = pair.event(json!({"type":"tick"}));
    let replace = reply["effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["type"] == "replace")
        .unwrap();
    assert_eq!(
        replace["rows"][0]["pose"][0].as_f64().unwrap().to_bits(),
        (-0.0f64).to_bits()
    );
    assert_eq!(pair.pictures, 0);
}
