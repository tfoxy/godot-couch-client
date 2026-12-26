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
    fn record(&mut self, frame: u32, cards: &[&str]) {
        self.sequence += 1;
        let objects: Vec<_> = cards
            .iter()
            .map(|id| {
                json!({"handle":format!("h{id}"),"generation":self.generation,"instanceId":id,"parent":null,
                    "group":null,"order":0,"flags":15,"bits":0,"bounds":[0,0,100,100],
                    "pose":[1,0,0,1,1,0],"focus":[0,0],"lift":[0,0]})
            })
            .collect();
        let text = json!({"type":"objects","viewGeneration":1,"sequence":self.sequence,
            "frame":frame,"objects":objects})
        .to_string();
        let r = self.call("profile_route", json!({"text":text}));
        assert_eq!(r["route"], "objects");
        self.ids = r["ids"].as_array().unwrap().clone();
    }

    /// The picture that is up: each card with its item generation, at x = frame.
    fn sync(&mut self, frame: u32, cards: &[(&str, u32)]) -> Value {
        self.frame = frame;
        let rows = |ids: &[Value], pose: bool| -> Vec<Value> {
            cards
                .iter()
                .filter(|(id, _)| has(ids, id))
                .map(|(id, generation)| {
                    let mut row = json!({"instanceId":id,"root":format!("r{id}"),"itemGeneration":generation});
                    if pose {
                        row["pose"] = json!([1, 0, 0, 1, frame, 0]);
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
