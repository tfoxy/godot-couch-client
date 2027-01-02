//! Exercise prediction through the same JSON control surface as both shells.
use couch_client_core::{call, Session};
use serde_json::{json, Value};

struct Fixture {
    session: Session,
    request: u32,
    now: u32,
    bounds: Value,
    device: &'static str,
    // Start profiles with a negotiated minor, so that touches are marked.
    minor: bool,
}

fn root(id: &str) -> Value {
    json!({"instanceId":id,"root":format!("r{id}"),"itemGeneration":1})
}

fn object(id: &str, flags: u32) -> Value {
    json!({"instanceId":id,"handle":format!("h{id}"),"generation":1,"parent":null,
        "group":null,"order":0,"flags":flags,"bits":43,"bounds":[0,0,200,200],
        "pose":[1,0,0,1,0,0],"lift":[0,0],"focus":[0,0]})
}

fn words(snapshot: &Value) -> Vec<u32> {
    let reply: Value =
        serde_json::from_str(&call("guest_snapshot", &snapshot.to_string())).unwrap();
    assert_eq!(reply, json!({"ok":true}));
    snapshot["input"]
        .as_str()
        .unwrap()
        .as_bytes()
        .chunks_exact(8)
        .map(|hex| {
            u32::from_str_radix(std::str::from_utf8(hex).unwrap(), 16)
                .unwrap()
                .swap_bytes()
        })
        .collect()
}

impl Fixture {
    fn new(readonly: bool) -> Self {
        Self::start(readonly, "mouse", false)
    }

    fn start(readonly: bool, device: &'static str, minor: bool) -> Self {
        let mut f = Self {
            device,
            minor,
            session: Session::new(),
            request: 0,
            now: 0,
            bounds: if readonly {
                json!([{"instanceId":"2","root":"r2","itemGeneration":1,"bounds":[3,4,200,300]}])
            } else {
                json!([])
            },
        };
        let input = json!({"schema":1,"settings":[],"presets":[],"actions":[],"seats":[],
            "gestures":{"peek":true,"drag":true,"scroll":true}});
        f.invoke(
            "profile_start",
            json!({"platform":"web","saved":null,"text":input.to_string()}),
        );
        f.event(json!({"type":"prediction_start","presentation":[1280,720]}));
        let s = f.grant(1, readonly, true);
        assert_eq!(s["effects"][0]["rows"].as_array().unwrap().len(), 1);
        assert_eq!(s["activeIds"], json!(["1"]));
        if readonly {
            assert_eq!(s["evidenceIds"], json!(["2"]));
        }
        f
    }

    fn invoke(&mut self, method: &str, mut args: Value) -> Value {
        self.now += 1;
        args["viewGeneration"] = 1.into();
        args["nowMs"] = self.now.into();
        if self.minor && method == "profile_start" {
            args["minor"] = 1.into();
        }
        let result: Value =
            serde_json::from_str(&self.session.call(method, &args.to_string())).unwrap();
        assert_eq!(result["ok"], true, "{method}: {result}");
        result
    }

    fn grant(&mut self, seq: u32, readonly: bool, complete: bool) -> Value {
        let mut objects = vec![object("1", 15)];
        let mut next = vec![root("1")];
        if readonly {
            objects.push(object("2", 0));
            if complete {
                next.push(root("2"));
            }
        }
        self.grant_table(seq, seq * 10, seq, objects, next)
    }

    fn grant_table(
        &mut self,
        seq: u32,
        frame: u32,
        picture: u32,
        objects: Vec<Value>,
        next: Vec<Value>,
    ) -> Value {
        let message = json!({"type":"objects","frame":frame,"viewGeneration":1,"sequence":seq,"objects":objects});
        let queued = self.invoke("profile_route", json!({"text":message.to_string()}));
        assert_eq!(queued["route"], "objects");
        let mut pose = root("1");
        pose["pose"] = json!([1, 0, 0, 1, 0, 0]);
        self.invoke(
            "gesture_sync",
            json!({"picture":{"frame":frame,"sequence":picture},
            "priorRoots":[root("1")],"priorPoses":[pose],"nextRoots":next}),
        )
    }

    fn event(&mut self, event: Value) -> Value {
        self.invoke("gesture_event", json!({"event":event}))
    }

    fn input(&mut self, kind: &str, x: u32, mapped: u32) -> Value {
        let result = self.event(
            json!({"type":kind,"pointer":1,"device":self.device,"presentation":[1280,720],"bounds":self.bounds,"logical":[x,10],"at":[x,10],
            "hit":{"handle":"h1","drawn":[x,10],"mapped":[mapped,10],"local":[mapped,10]}}),
        );
        assert_eq!(result["consumed"], true);
        for e in result["effects"].as_array().unwrap() {
            if e["type"] == "input" {
                self.request += 1;
                let sent =
                    self.event(json!({"type":"sent","token":e["token"],"requestId":self.request}));
                assert_eq!(sent["effects"], json!([]));
            }
        }
        result
    }

    fn take(&mut self) -> Value {
        self.event(json!({"type":"prediction_take",
            "bounds":self.bounds}))
    }

    fn apply(&mut self, handles: &[u32]) -> Value {
        let commands: Vec<_> = handles
            .iter()
            .map(|h| {
                json!({"handle":h,"generation":1,"ops":3,
            "palette":0,"pose":[1,0,0,1,70,0]})
            })
            .collect();
        self.event(json!({"type":"prediction_apply","batch":{"ok":true,"redraw":false,"commands":commands}}))
    }
}

fn job(f: &mut Fixture) -> Vec<Vec<u32>> {
    let result = f.take();
    assert!(result.get("predictionFallback").is_none(), "{result}");
    let submitted = f.now;
    let current = f.event(json!({"type":"prediction_current"}));
    let mut inputs = result["replay"].as_array().cloned().unwrap_or_default();
    if result.get("replay").is_some() {
        assert!(!inputs.is_empty());
    }
    inputs.push(result["snapshot"].clone());
    let decoded: Vec<_> = inputs.iter().map(words).collect();
    let last = decoded.last().unwrap();
    assert!(decoded.len() <= 8);
    assert_eq!(last[6], submitted);
    assert_eq!(current["current"]["call"], last[3]);
    assert_eq!(
        current["current"]["bindings"],
        result["snapshot"]["bindings"]
    );
    for (input, data) in inputs.iter().zip(&decoded).take(inputs.len() - 1) {
        assert_eq!(&data[12..14], &[0, 0]);
        let event_start = 16 + 28 * data[10] as usize;
        assert_eq!(
            data[6],
            data[event_start + 12 * (data[11] as usize - 1) + 6]
        );
        let output: String = data[..6]
            .iter()
            .chain(&[0, 0])
            .flat_map(|word| word.to_le_bytes())
            .map(|byte| format!("{byte:02x}"))
            .collect();
        let reply: Value = serde_json::from_str(&call(
            "guest_batch",
            &json!({
                "input":input["input"],"bindings":input["bindings"],
                "current":current["current"],"output":output
            })
            .to_string(),
        ))
        .unwrap();
        assert_eq!(reply, json!({"error":"stale_picture"}));
    }
    for pair in decoded.windows(2) {
        assert_eq!(pair[0][2], pair[1][2]);
        assert_eq!(pair[0][3] + 1, pair[1][3]);
    }
    decoded
}

fn events(data: &[u32]) -> Vec<(u32, u32)> {
    data[16 + 28 * data[10] as usize..]
        .chunks_exact(12)
        .take(data[11] as usize)
        .map(|row| (row[2], row[3]))
        .collect()
}

#[test]
fn drag_samples_and_out_of_order_results_survive_a_busy_runner() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    let first = words(&f.take()["snapshot"]);
    assert_eq!(&first[10..14], &[2, 2, 0, 0]);
    assert_eq!(first[16 + 28 + 8], 3f32.to_bits());
    f.input("move", 20, 20);
    f.input("move", 30, 20);
    f.input("move", 40, 20);
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        Value::Null
    );
    assert_eq!(f.apply(&[1])["effects"], json!([]));
    for id in [4, 2] {
        f.event(json!({"type":"result","requestId":id,"outcome":"ok","hostFrame":19}));
    }
    f.grant(2, true, true);
    let next = f.take();
    let data = words(&next["snapshot"]);
    assert_eq!(next["snapshot"]["bindings"][1]["ops"], 0);
    assert_eq!(&data[10..14], &[2, 3, 2, 1]);
    let events = &data[16 + 56..];
    for (index, kind) in [4, 5, 5].into_iter().enumerate() {
        let offset = index * 12;
        assert_eq!(events[offset + 2], kind);
        assert_eq!(events[offset + 3], index as u32 + 2);
        assert_eq!(f32::from_bits(events[offset + 7]), (20 + index * 10) as f32);
        assert_eq!(f32::from_bits(events[offset + 9]), 20.);
    }
    assert_eq!(events[36 + 1], 4);
    assert_eq!(events[42 + 1], 2);
    assert_eq!(&events[48..], &[2, 20, 1, 1, 0, 43]);
    let current = f.event(json!({"type":"prediction_current"}));
    assert_eq!(current["current"]["call"], 2);
    assert_eq!(current["current"]["bindings"], next["snapshot"]["bindings"]);
    let draw = f.apply(&[1]);
    assert_eq!(draw["effects"][0]["rows"][0]["drawn"][4], 70);
    assert!(
        f.take().get("snapshot").is_none(),
        "redraw must not invent evidence"
    );
    let restore = f.event(json!({"type":"prediction_stop"}));
    assert_eq!(
        restore["effects"][0]["rows"][0]["drawn"][4].as_f64(),
        Some(30.)
    );
    assert_eq!(restore["capture"]["pointer"], 1);
    f.input("up", 40, 10);
    assert_eq!(f.request, 5);
}

#[test]
fn no_partial_write_or_press_cancellation_when_a_fails() {
    for failure in ["readonly", "bounds", "root"] {
        let mut f = Fixture::new(true);
        f.input("down", 10, 10);
        let reply = match failure {
            "readonly" => {
                f.take();
                f.apply(&[1, 2])
            }
            "bounds" => f.event(json!({"type":"prediction_take","bounds":[]})),
            _ => f.grant(2, true, false),
        };
        if failure == "readonly" {
            assert_eq!(reply["predictionFallback"], true, "{failure}");
            assert_eq!(reply["predictionReason"], "invalid_batch");
            assert!(f.apply(&[1]).get("predictionFallback").is_none());
        } else {
            assert!(reply.get("predictionFallback").is_none(), "{failure}");
            assert!(reply.get("snapshot").is_none());
            assert_eq!(reply["evidenceIds"], json!(["2"]));
            let data = words(&f.take()["snapshot"]);
            assert_eq!(events(&data), [(1, 0), (3, 1)]);
            assert_eq!(data[10], 2);
        }
        assert_eq!(reply["capture"]["handle"], "h1");
        assert_eq!(reply["effects"], json!([]));
        let restored = f.event(json!({"type":"prediction_stop"}));
        assert_eq!(
            restored["effects"][0]["rows"][0]["drawn"],
            json!([1, 0, 0, 1, 0, 0])
        );
        assert!(restored.get("predictionFallback").is_none());
        f.input("up", 10, 10);
        assert_eq!(f.request, 2);
    }
}

#[test]
fn evidence_overflow_retires_prediction_and_preserves_normal_input() {
    for timely in [false, true] {
        let mut f = Fixture::new(true);
        f.input("down", 10, 10);
        f.input("move", 20, 20);
        let old = words(&f.take()["snapshot"]);
        if timely {
            for request in 1..=2 {
                f.event(json!({"type":"result","requestId":request,"outcome":"ok","hostFrame":u32::MAX}));
            }
        }
        for _ in 0..66 {
            let r = f.input("move", 20, 10);
            assert!(r.get("predictionFallback").is_none());
            assert_eq!(r["capture"]["pointer"], 1);
            if timely {
                f.event(json!({"type":"result","requestId":f.request,"outcome":"ok","hostFrame":u32::MAX}));
            }
        }
        assert!(
            f.take().get("snapshot").is_none(),
            "backlog retires queued work"
        );
        let moved = f.input("move", 30, 20);
        assert_eq!(moved["capture"]["pointer"], 1);
        let data = words(&f.take()["snapshot"]);
        assert_eq!(data[2], old[2] + 1);
        assert_eq!(&data[10..14], &[2, 2, 0, 0]);
        assert_eq!(events(&data), [(1, 0), (4, 69)]);
        assert_eq!(data[16 + 28 + 8], 3f32.to_bits());
        balanced(&f.input("up", 30, 10));
        assert_eq!(f.request, 70);
    }
}

#[test]
fn missing_sample_bounds_retire_and_resume_on_the_next_valid_move() {
    for losses in [1, 2] {
        let mut f = Fixture::new(true);
        let original = f.input("down", 10, 10);
        let inputs: Vec<_> = original["effects"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|e| e["type"] == "input")
            .collect();
        assert_eq!(inputs.len(), 1);
        assert_eq!(inputs[0]["action"]["pressed"], true);
        f.input("move", 20, 20);
        let old = words(&f.take()["snapshot"]);
        let bounds = std::mem::replace(&mut f.bounds, json!([]));
        for i in 0..losses {
            let lost = f.input("move", 30 + i * 10, 20);
            assert!(lost.get("predictionFallback").is_none());
            assert_eq!(lost["capture"]["pointer"], 1);
            assert_eq!(lost["evidenceIds"], json!(["2"]));
            assert!(f.take().get("snapshot").is_none());
        }
        assert_eq!(
            f.event(json!({"type":"prediction_current"}))["current"],
            Value::Null
        );
        assert_eq!(f.apply(&[1])["effects"], json!([]));
        f.event(json!({"type":"result","requestId":2,"outcome":"ok","hostFrame":19}));
        f.bounds = bounds;
        let x = 30 + losses * 10;
        let resumed = f.input("move", x, 20);
        assert!(resumed.get("predictionFallback").is_none());
        let data = words(&f.take()["snapshot"]);
        assert_eq!(&data[2..4], &[old[2] + 1, old[3] + 1]);
        assert_eq!(&data[10..14], &[2, 2, 0, 0]);
        assert_eq!(events(&data), [(1, 0), (4, 3 + losses)]);
        assert_eq!(data[16 + 28 + 8], 3f32.to_bits());
        let anchor = &data[16 + 56..];
        assert_eq!(f32::from_bits(anchor[7]), (x - 10) as f32);
        assert_eq!(f32::from_bits(anchor[9]), 10.);
        balanced(&f.input("up", x, 10));
        assert_eq!(f.request, 4 + losses);
    }
}

#[test]
fn four_reanchors_are_available_until_the_next_down() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    f.input("move", 20, 20);
    let old = words(&f.take()["snapshot"]);
    let bounds = f.bounds.clone();
    for loss in 1..=5 {
        f.bounds = json!([]);
        let lost = f.input("move", 20, 10);
        assert!(lost.get("predictionFallback").is_none());
        assert!(f.take().get("snapshot").is_none());
        f.bounds = bounds.clone();
        f.input("move", 20, 10);
        let job = f.take();
        if loss <= 4 {
            let data = words(&job["snapshot"]);
            assert_eq!(data[2], old[2] + loss);
            assert_eq!(events(&data), [(1, 0), (4, 2 + 2 * loss)]);
        } else {
            assert!(job.get("snapshot").is_none());
        }
    }
    balanced(&f.input("up", 20, 10));
    assert!(f.take().get("snapshot").is_none());
    f.input("down", 10, 10);
    let data = words(&f.take()["snapshot"]);
    assert_eq!(data[2], old[2] + 5);
    assert_eq!(events(&data), [(1, 0), (3, 14)]);
    balanced(&f.input("up", 10, 10));
}

#[test]
fn ninth_input_retires_even_when_only_the_submission_table_changed() {
    for change_at_take in [false, true] {
        let mut f = Fixture::new(true);
        f.input("down", 10, 10);
        let old = words(&f.take()["snapshot"]);
        let moves = if change_at_take { 8 } else { 9 };
        for i in 0..moves {
            f.bounds[0]["bounds"][0] = (4 + i).into();
            let r = f.input("move", 20, if i == 0 { 20 } else { 10 });
            assert!(r.get("predictionFallback").is_none());
        }
        if change_at_take {
            f.bounds[0]["bounds"][0] = 12.into();
        }
        let retired = f.take();
        assert!(retired.get("predictionFallback").is_none());
        assert!(retired.get("snapshot").is_none());
        // For retirement during take, a subsequent ready take unblocks collection.
        if change_at_take {
            f.input("move", 20, 10);
            assert!(f.take().get("snapshot").is_none());
        }
        f.input("move", 20, 10);
        let data = words(&f.take()["snapshot"]);
        assert_eq!(data[2], old[2] + 1);
        assert_eq!(events(&data), [(1, 0), (4, f.request)]);
        assert_eq!(data[16 + 28 + 8], 12f32.to_bits());
        balanced(&f.input("up", 20, 10));
    }
}

#[test]
fn full_root_dictionary_retires_then_predicts_again() {
    let mut f = Fixture::new(false);
    f.input("down", 10, 10);
    let old = words(&f.take()["snapshot"]);
    f.event(json!({"type":"result","requestId":1,"outcome":"ok","hostFrame":u32::MAX}));
    for seq in 2..=67 {
        let mut objects = vec![object("1", 15)];
        let mut roots = vec![root("1")];
        let mut bounds = Vec::new();
        // 63 distinct read-only roots per submission. 65 submissions fill
        // the dictionary while keeping the view's handle budget unchanged.
        for i in 2..=64 {
            let id = i.to_string();
            let mut item = object(&id, 0);
            item["generation"] = seq.into();
            objects.push(item);
            let mut binding = root(&id);
            binding["root"] = format!("r{seq}-{i}").into();
            roots.push(binding.clone());
            binding["bounds"] = json!([3, 4, 200, 300]);
            bounds.push(binding);
        }
        f.now += 20;
        f.grant_table(seq, seq * 10, seq, objects, roots);
        f.bounds = Value::Array(bounds);
        f.input("move", 20, if seq == 2 { 20 } else { 10 });
        f.event(json!({"type":"result","requestId":f.request,"outcome":"ok","hostFrame":u32::MAX}));
        let taken = f.take();
        assert!(taken.get("predictionFallback").is_none(), "sequence {seq}");
        if seq <= 66 {
            let data = words(&taken["snapshot"]);
            assert_eq!(data[2], old[2]);
            assert_eq!(data[10], 64);
        } else {
            assert!(taken.get("snapshot").is_none(), "dictionary full");
        }
    }
    f.input("move", 20, 10);
    let data = words(&f.take()["snapshot"]);
    assert_eq!(data[2], old[2] + 1);
    assert_eq!(data[10], 64);
    assert_eq!(events(&data), [(1, 0), (4, f.request)]);
    balanced(&f.input("up", 20, 10));
}

#[test]
fn picture_backlog_waits_for_a_ready_take() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    f.input("move", 20, 20);
    let old = words(&f.take()["snapshot"]);
    for seq in 2..=66 {
        f.now += 20;
        let shown = f.grant(seq, true, true);
        assert!(shown.get("predictionFallback").is_none(), "sequence {seq}");
        assert_eq!(shown["capture"]["pointer"], 1);
    }
    f.input("move", 20, 10);
    assert!(f.take().get("snapshot").is_none());
    f.input("move", 20, 10);
    let data = words(&f.take()["snapshot"]);
    assert_eq!(data[2], old[2] + 1);
    assert_eq!(events(&data), [(1, 0), (4, 4)]);
    assert_eq!(&data[12..14], &[0, 0]);
}

#[test]
fn request_and_reply_backlogs_retire_independently_of_sample_count() {
    for replies in [false, true] {
        let mut f = Fixture::new(false);
        f.input("down", 10, 10);
        let old = words(&f.take()["snapshot"]);
        for i in 0..63 {
            f.input("move", 20, if i == 0 { 20 } else { 10 });
            words(&f.take()["snapshot"]);
        }
        assert_eq!(f.request, 64);
        if replies {
            for request in 1..=64 {
                f.event(json!({"type":"result","requestId":request,"outcome":"ok","hostFrame":u32::MAX}));
            }
        }
        f.input("move", 20, 10);
        if replies {
            f.event(json!({"type":"result","requestId":65,"outcome":"ok","hostFrame":u32::MAX}));
        }
        let retired = f.take();
        assert!(retired.get("predictionFallback").is_none());
        assert!(retired.get("snapshot").is_none());
        f.input("move", 20, 10);
        let data = words(&f.take()["snapshot"]);
        assert_eq!(data[2], old[2] + 1);
        assert_eq!(&data[11..14], &[2, 0, 0]);
        assert_eq!(events(&data), [(1, 0), (4, 66)]);
        balanced(&f.input("up", 20, 10));
    }
}

#[test]
fn suspended_cancel_retires_the_layout() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    let old = words(&f.take()["snapshot"]);
    f.input("move", 20, 20);
    let cancelled = f.event(json!({"type":"cancel","reason":"suspended"}));
    balanced(&cancelled);
    let release = cancelled["effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["type"] == "input")
        .unwrap();
    f.event(json!({"type":"sent","token":release["token"],"requestId":3}));
    f.request = 3;
    assert!(f.take().get("snapshot").is_none());
    f.grant(2, true, true);
    f.input("down", 10, 10);
    let data = words(&f.take()["snapshot"]);
    assert_eq!(data[2], old[2] + 1);
    assert_eq!(events(&data), [(1, 0), (3, 4)]);
}

#[test]
fn cancel_and_release_have_one_matching_request_and_no_idle_picture_work() {
    for end in [6, 7] {
        let mut f = Fixture::new(false);
        f.input("down", 10, 10);
        f.input("move", 20, 20);
        if end == 6 {
            f.input("up", 20, 10);
        } else {
            let cancelled = f.event(json!({"type":"cancel","reason":"pointerLost"}));
            let inputs: Vec<_> = cancelled["effects"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|e| e["type"] == "input")
                .collect();
            assert_eq!(inputs.len(), 1);
            assert_eq!(inputs[0]["action"]["pressed"], false);
            assert!(f.take().get("snapshot").is_none(), "wait for sent");
            f.event(json!({"type":"sent","token":inputs[0]["token"],"requestId":3}));
        }
        let inputs = job(&mut f);
        assert_eq!(inputs.len(), if end == 6 { 1 } else { 2 });
        let data = &inputs[0];
        let offset = 16 + 28 * data[10] as usize + 3 * 12;
        assert_eq!(data[11], 4);
        if end == 7 {
            assert_eq!(&inputs[1][10..14], &[0, 0, 0, 0]);
        }
        assert_eq!(&data[offset + 2..offset + 6], &[end, 3, 1, 1]);
        f.apply(&[]);
        if end == 7 {
            for request in 1..=3 {
                f.event(json!({"type":"result","requestId":request,"outcome":"ok","hostFrame":19}));
            }
        }
        f.grant(2, false, true);
        assert!(f.take().get("snapshot").is_none());
    }
}

// The marks travel on the wire actions only: the predictor reads the same
// bytes with them and without.
#[test]
fn touch_marks_leave_the_predictor_input_unchanged() {
    for end in ["up", "cancel"] {
        let [plain, marked] = [false, true].map(|minor| {
            let mut f = Fixture::start(true, "touch", minor);
            let mut replies = vec![
                f.input("down", 10, 10),
                f.input("move", 20, 20),
                f.input("move", 30, 20),
            ];
            if end == "up" {
                replies.push(f.input("up", 30, 10));
            } else {
                let cancelled = f.event(json!({"type":"cancel","reason":"pointerLost"}));
                let token = &cancelled["effects"][0]["token"];
                f.event(json!({"type":"sent","token":token,"requestId":4}));
                replies.push(cancelled);
            }
            let actions: Vec<Value> = replies
                .iter()
                .flat_map(|r| r["effects"].as_array().unwrap())
                .filter(|e| e["type"] == "input")
                .map(|e| e["action"].clone())
                .collect();
            (actions, job(&mut f))
        });
        assert_eq!(plain.1, marked.1, "{end}");
        assert_eq!(plain.0.len(), 4, "{end}");
        let mut expected = plain.0;
        for action in &mut expected {
            action["pointer"] = "touchGesture".into();
        }
        if end == "cancel" {
            expected[3]["cancelled"] = true.into();
        }
        assert_eq!(marked.0, expected, "{end}");
    }
}

#[test]
fn generations_are_shared_across_roles_and_downgrade() {
    for downgrade in [false, true] {
        let mut f = Fixture::new(true);
        // Advance the read-only handle while an unrelated interactive
        // root stays bound. The generation budget belongs to the view.
        let mut observed = object("2", 0);
        observed["generation"] = 7.into();
        let mut message = json!({"type":"objects","frame":10,"viewGeneration":1,"sequence":2,
            "objects":[object("1",15),observed]});
        let sync = json!({"picture":{"frame":10,"sequence":1},"priorRoots":[root("1")],
            "priorPoses":[],"nextRoots":[root("1"),root("2")]});
        let queued = f.invoke("profile_route", json!({"text":message.to_string()}));
        assert_eq!(queued["route"], "objects");
        let accepted = f.invoke("gesture_sync", sync.clone());
        assert_eq!(accepted["evidenceIds"], json!(["2"]));
        if downgrade {
            f.event(json!({"type":"prediction_stop"}));
        }

        message["objects"][1]["flags"] = 15.into();
        for (seq, generation) in [(3, 1), (4, 7)] {
            message["sequence"] = seq.into();
            message["objects"][1]["generation"] = generation.into();
            let queued = f.invoke("profile_route", json!({"text":message.to_string()}));
            assert_eq!(
                queued["route"], "ignored",
                "downgrade {downgrade}, generation {generation}"
            );
        }

        // Direct update has its own atomic validation even when the
        // pre-queue candidate check isn't used.
        let mut roots = sync["nextRoots"].clone();
        roots[1]["root"] = "replacement".into();
        let rejected: Value = serde_json::from_str(
            &f.session.call(
                "movement_update",
                &json!({
                    "viewGeneration":1,"nowMs":f.now,"receivedMs":f.now,"appliedFrame":10,
                    "text":message.to_string(),"roots":roots
                })
                .to_string(),
            ),
        )
        .unwrap();
        assert_eq!(rejected, json!({"error":"stale_generation"}));
        message["objects"][1]["generation"] = 8.into();
        let queued = f.invoke("profile_route", json!({"text":message.to_string()}));
        assert_eq!(queued["route"], "objects");
        let mut updated = sync;
        updated["nextRoots"] = roots;
        let r = f.invoke("gesture_sync", updated);
        assert_eq!(r["activeIds"], json!(["1", "2"]));
        assert_eq!(r["effects"][0]["rows"][1]["root"], "replacement");
    }
}

#[test]
fn delayed_samples_cannot_use_new_or_missing_bounds() {
    for change in ["between samples", "before submit", "disappeared"] {
        let mut f = Fixture::new(true);
        f.input("down", 10, 10);
        f.take();
        f.input("move", 20, 20);
        let captured = f.now - 1;
        match change {
            "between samples" => {
                f.bounds[0]["bounds"][0] = 11.into();
                f.input("move", 30, 20);
            }
            "before submit" => {
                f.bounds[0]["bounds"][0] = 11.into();
            }
            _ => {
                f.grant(2, false, true);
            }
        }
        let inputs = job(&mut f);
        assert_eq!(inputs.len(), 2, "{change}");
        assert_eq!(inputs[0][6], captured);
        assert_eq!(&inputs[0][4..6], &[1, 10]);
        assert_eq!(inputs[0][16 + 28 + 8], 3f32.to_bits());
        assert_eq!(events(&inputs[0]), [(4, 2)]);
        assert_eq!(&inputs[0][12..14], &[0, 0]);
        if change == "disappeared" {
            assert_eq!(inputs[1][10], 1);
            assert_eq!(&inputs[1][4..6], &[2, 20]);
        } else {
            assert_eq!(inputs[1][16 + 28 + 8], 11f32.to_bits());
        }
        assert_eq!(
            events(&inputs[1]),
            if change == "between samples" {
                vec![(5, 3)]
            } else {
                vec![]
            }
        );
        let x = if change == "between samples" { 30 } else { 20 };
        f.input("up", x, 10);
        assert_eq!(f.request, if change == "between samples" { 4 } else { 3 });
    }
}

#[test]
fn readonly_table_changes_preserve_queued_samples() {
    for change in ["bits", "removed", "added"] {
        let mut f = Fixture::new(change != "added");
        f.input("down", 10, 10);
        f.input("move", 20, 20);
        let captured = f.now - 1;
        let mut objects = vec![object("1", 15)];
        let mut roots = vec![root("1")];
        if change != "removed" {
            let mut observed = object("2", 0);
            observed["bits"] = 44.into();
            objects.push(observed);
            roots.push(root("2"));
            f.bounds =
                json!([{"instanceId":"2","root":"r2","itemGeneration":1,"bounds":[3,4,200,300]}]);
        } else {
            f.bounds = json!([]);
        }
        let shown = f.grant_table(2, 10, 1, objects, roots);
        assert!(shown.get("predictionFallback").is_none(), "{change}");
        let moved = f.input("move", 30, 20);
        assert!(moved.get("predictionFallback").is_none(), "{change}");
        let inputs = job(&mut f);
        assert_eq!(inputs.len(), 2, "{change}");
        assert_eq!(inputs[0][6], captured);
        assert_eq!(events(&inputs[0]), [(1, 0), (3, 1), (4, 2)]);
        assert_eq!(events(&inputs[1]), [(5, 3)]);
        assert_eq!(inputs[0][10], if change == "added" { 1 } else { 2 });
        assert_eq!(inputs[1][10], if change == "removed" { 1 } else { 2 });
        if change != "added" {
            assert_eq!(inputs[0][16 + 28 + 7], 43);
            assert_eq!(inputs[0][16 + 28 + 8], 3f32.to_bits());
        }
        if change != "removed" {
            assert_eq!(inputs[1][16 + 28 + 7], 44);
            assert_eq!(inputs[1][16 + 28 + 8], 3f32.to_bits());
        }
        f.input("up", 30, 10);
        assert_eq!(f.request, 4);
    }
}

#[test]
fn readonly_bits_change_invalidates_a_reply_on_the_same_picture() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    words(&f.take()["snapshot"]);
    let mut observed = object("2", 0);
    observed["bits"] = 44.into();
    f.grant_table(
        2,
        10,
        1,
        vec![object("1", 15), observed],
        vec![root("1"), root("2")],
    );
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        Value::Null
    );
    assert_eq!(f.apply(&[1])["effects"], json!([]));
}

#[test]
fn geometry_comparison_preserves_signed_zero_bits() {
    let mut f = Fixture::new(true);
    f.bounds[0]["bounds"][0] = json!(-0.0);
    f.input("down", 10, 10);
    f.bounds[0]["bounds"][0] = json!(0.0);
    f.input("move", 20, 20);
    let inputs = job(&mut f);
    assert_eq!(inputs.len(), 2);
    assert_eq!(inputs[0][16 + 28 + 8], (-0.0f32).to_bits());
    assert_eq!(inputs[1][16 + 28 + 8], 0f32.to_bits());
    let mut observed = object("2", 0);
    observed["focus"][0] = json!(-0.0);
    f.grant_table(
        2,
        10,
        1,
        vec![object("1", 15), observed],
        vec![root("1"), root("2")],
    );
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        Value::Null
    );
}

#[test]
fn replay_keeps_captured_picture_and_drawn_pose_after_cancel() {
    for cancel in [false, true] {
        let mut f = Fixture::new(false);
        f.input("down", 10, 10);
        f.input("move", 20, 20);
        f.input("move", 30, 20);
        if cancel {
            f.grant(2, false, true);
            let result = f.event(json!({"type":"cancel","reason":"pointerLost"}));
            let release = result["effects"]
                .as_array()
                .unwrap()
                .iter()
                .find(|e| e["type"] == "input")
                .unwrap();
            f.event(json!({"type":"sent","token":release["token"],"requestId":4}));
        }
        let inputs = job(&mut f);
        if cancel {
            assert_eq!(inputs.len(), 2);
            assert_eq!(&inputs[0][4..6], &[1, 10]);
            assert_eq!(inputs[0][16 + 22], 10f32.to_bits());
            assert_eq!(events(&inputs[0]), [(1, 0), (3, 1), (4, 2), (5, 3), (7, 4)]);
            assert_eq!(&inputs[1][4..6], &[2, 20]);
        } else {
            assert_eq!(inputs.len(), 1);
            assert_eq!(inputs[0][16 + 22], 20f32.to_bits());
            assert_eq!(events(&inputs[0]), [(1, 0), (3, 1), (4, 2), (5, 3)]);
        }
    }
}

#[test]
fn picture_only_reflow_preserves_signed_zero_bits() {
    let mut f = Fixture::new(false);
    f.input("down", 10, 10);
    f.invoke(
        "gesture_sync",
        json!({"picture":{"frame":20,"sequence":2},"priorRoots":[root("1")],
            "priorPoses":[{"instanceId":"1","root":"r1","itemGeneration":1,
                "pose":[1,0,0,1,0,-0.0]}],"nextRoots":[]}),
    );
    f.input("move", 20, 20);
    let inputs = job(&mut f);
    assert_eq!(inputs.len(), 2);
    assert_eq!(&inputs[0][4..6], &[1, 10]);
    assert_eq!(&inputs[1][4..6], &[2, 20]);
    assert_eq!(inputs[0][16 + 17], 0f32.to_bits());
    assert_eq!(inputs[1][16 + 17], (-0.0f32).to_bits());
    assert_eq!(events(&inputs[0]), [(1, 0), (3, 1)]);
    assert_eq!(events(&inputs[1]), [(4, 2)]);
}

#[test]
fn equivalent_numeric_spellings_keep_twenty_moves_in_one_input() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    for i in 0..20 {
        let mut writable = object("1", 15);
        let mut observed = object("2", 0);
        if i % 2 == 0 {
            writable["pose"] = json!([1.0, 0.0, 0.0, 1.0, 0.0, 0.0]);
            writable["generation"] = json!(1.0);
            observed["order"] = json!(0.0);
            observed["flags"] = json!(0.0);
            observed["bits"] = json!(43.0);
            observed["focus"] = json!([0.0, 0.0]);
        }
        f.grant_table(
            i + 2,
            10,
            1,
            vec![writable, observed],
            vec![root("1"), root("2")],
        );
        f.input("move", 20, if i == 0 { 20 } else { 10 });
    }
    let inputs = job(&mut f);
    assert_eq!(inputs.len(), 1);
    let mut expected = vec![(1, 0), (3, 1), (4, 2)];
    expected.extend((3..=21).map(|request| (5, request)));
    assert_eq!(events(&inputs[0]), expected);
}

#[test]
fn equivalent_numeric_spellings_keep_a_submitted_reply_current() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    words(&f.take()["snapshot"]);
    let current = f.event(json!({"type":"prediction_current"}))["current"].clone();
    let mut observed = object("2", 0);
    observed["focus"] = json!([0.0, 0.0]);
    observed["bits"] = json!(43.0);
    f.grant_table(
        2,
        10,
        1,
        vec![object("1", 15), observed],
        vec![root("1"), root("2")],
    );
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        current
    );
}

#[test]
fn released_card_disappears_before_submission() {
    let mut f = Fixture::new(false);
    f.input("down", 10, 10);
    f.input("move", 20, 20);
    f.input("up", 20, 10);
    f.grant_table(2, 20, 2, vec![], vec![]);
    let inputs = job(&mut f);
    assert_eq!(inputs.len(), 2);
    assert_eq!(inputs[0][10], 1);
    assert_eq!(events(&inputs[0]), [(1, 0), (3, 1), (4, 2), (6, 3)]);
    assert_eq!(inputs[1][10..12], [0, 0]);
}

#[test]
fn eight_inputs_include_the_table_at_submission() {
    for change_at_take in [false, true] {
        let mut f = Fixture::new(true);
        f.input("down", 10, 10);
        let moves = if change_at_take { 6 } else { 7 };
        for i in 0..moves {
            f.bounds[0]["bounds"][0] = (4 + i).into();
            let r = f.input("move", 20, if i == 0 { 20 } else { 10 });
            assert!(r.get("predictionFallback").is_none());
        }
        if change_at_take {
            f.bounds[0]["bounds"][0] = 10.into();
        }
        let inputs = job(&mut f);
        assert_eq!(inputs.len(), 8);
        for (i, data) in inputs.iter().enumerate() {
            assert_eq!(data[16 + 28 + 8], ((3 + i) as f32).to_bits());
            if i == 0 {
                assert_eq!(events(data), [(1, 0), (3, 1)]);
            } else if i == 7 && change_at_take {
                assert!(events(data).is_empty());
            } else {
                assert_eq!(events(data), [(if i == 1 { 4 } else { 5 }, i as u32 + 1)]);
            }
        }
    }
}

fn change_roots(f: &mut Fixture, roots: Value) -> Value {
    let result = f.invoke(
        "gesture_sync",
        json!({
            "picture":{"frame":20,"sequence":2},"priorRoots":roots,"priorPoses":[],"nextRoots":[]
        }),
    );
    assert_eq!(result["activeIds"], json!([]));
    assert_eq!(result["capture"], Value::Null);
    let effects = result["effects"].as_array().unwrap();
    assert_eq!(effects.len(), 3);
    assert_eq!(effects[0]["type"], "input");
    assert_eq!(effects[0]["action"]["pressed"], false);
    assert_eq!(effects[1]["type"], "releasePointer");
    assert_eq!(effects[2]["type"], "clear");
    f.request += 1;
    f.event(json!({"type":"sent","token":effects[0]["token"],"requestId":f.request}));
    result
}

#[test]
fn writable_generation_change_retires_the_drag_and_predicts_only_with_a_fresh_grant() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    let old = words(&f.take()["snapshot"]);
    f.input("move", 20, 20);
    let mut changed = root("1");
    changed["itemGeneration"] = 94.into();
    let cleared = change_roots(&mut f, json!([changed]));
    assert_eq!(cleared["evidenceIds"], json!([]));
    assert!(cleared.get("predictionFallback").is_none());
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        Value::Null
    );
    assert_eq!(f.apply(&[1])["effects"], json!([]));
    f.input("up", 20, 10);
    assert_eq!(f.request, 3, "no second release");
    let idle = f.event(json!({"type":"prediction_take","bounds":[]}));
    assert!(idle.get("snapshot").is_none());
    assert!(idle.get("predictionFallback").is_none());

    let mut message = json!({"type":"objects","frame":30,"sequence":3,"viewGeneration":1,
        "objects":[object("1",15),object("2",0)]});
    let rejected = f.invoke("profile_route", json!({"text":message.to_string()}));
    assert_eq!(rejected["route"], "ignored");
    message["objects"][0]["generation"] = 2.into();
    let queued = f.invoke("profile_route", json!({"text":message.to_string()}));
    assert_eq!(queued["route"], "objects");
    let fresh = f.invoke(
        "gesture_sync",
        json!({"picture":{"frame":30,"sequence":3},
        "priorRoots":[],"priorPoses":[],"nextRoots":[changed, root("2")]}),
    );
    assert_eq!(fresh["activeIds"], json!(["1"]));
    assert_eq!(fresh["evidenceIds"], json!(["2"]));
    assert!(f.take().get("snapshot").is_none());
    f.input("down", 10, 10);
    f.event(json!({"type":"result","requestId":2,"outcome":"ok","hostFrame":29}));
    let next = f.take();
    let data = words(&next["snapshot"]);
    assert_eq!(&data[2..4], &[old[2] + 1, old[3] + 1]);
    assert_eq!(
        &data[10..14],
        &[2, 2, 0, 0],
        "no retired events, replies or pictures"
    );
    assert_eq!(data[16 + 56 + 12 + 3], 4, "only the new press");
    let drawn = f.event(
        json!({"type":"prediction_apply","batch":{"ok":true,"redraw":false,
        "commands":[{"handle":1,"generation":2,"ops":1,"palette":0,"pose":[1,0,0,1,70,0]}]}}),
    );
    let row = &drawn["effects"][0]["rows"][0];
    assert_eq!(row["itemGeneration"], 94);
    assert_eq!(row["drawn"][4], 70);
}

#[test]
fn ambiguous_missing_replaced_or_expired_roots_cannot_retire_queued_geometry() {
    let mut changed = root("1");
    changed["itemGeneration"] = 2.into();
    let mut replaced = changed.clone();
    replaced["root"] = "r3".into();
    let mut malformed = changed.clone();
    malformed["extra"] = true.into();
    for (roots, delay) in [
        (json!([]), 0),
        (json!([changed, changed]), 0),
        (json!([replaced]), 0),
        (json!([malformed]), 0),
        (json!([changed]), 500),
    ] {
        let mut f = Fixture::new(true);
        f.input("down", 10, 10);
        f.now += delay;
        change_roots(&mut f, roots);
        f.bounds = json!([]);
        let inputs = job(&mut f);
        assert_eq!(inputs.len(), 2);
        assert_eq!(inputs[0][10], 2);
        assert_eq!(inputs[0][16 + 28 + 8], 3f32.to_bits());
        assert_eq!(events(&inputs[0]), [(1, 0), (3, 1), (7, 2)]);
        assert_eq!(&inputs[1][10..14], &[0, 0, 0, 0]);
    }
}

#[test]
fn generation_change_retires_overflow_and_balances_cancel() {
    let mut f = Fixture::new(true);
    f.input("down", 10, 10);
    // Down and press occupy two slots. Cancel will be event 65.
    for i in 0..62 {
        let reply = f.input("move", 20, if i == 0 { 20 } else { 10 });
        assert!(reply.get("predictionFallback").is_none());
    }
    let mut changed = root("1");
    changed["itemGeneration"] = 2.into();
    let result = change_roots(&mut f, json!([changed]));
    assert!(result.get("predictionFallback").is_none());
    assert_eq!(f.request, 64);
    assert!(f.take().get("snapshot").is_none());
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        Value::Null
    );
    f.input("up", 20, 10);
    assert_eq!(f.request, 64, "no second release");
}

// The receiver and control channel can advance in either order. Keep a
// single host press through a verified handoff, never through a failed one.
fn draggable(held: bool) -> Value {
    let mut item = object("1", if held { 1 } else { 15 });
    item["generation"] = if held { 2.into() } else { 1.into() };
    item["group"] = "g".into();
    item["drag"] = json!({"id":"d1","held":held});
    item
}

fn offer_drag(f: &mut Fixture, seq: u32, objects: Value) -> Value {
    let message = json!({"type":"objects","frame":seq*10,"viewGeneration":1,"sequence":seq,
        "objects":objects});
    f.invoke("profile_route", json!({"text":message.to_string()}))
}

fn show_drag(f: &mut Fixture, seq: u32, generation: u32, grant: bool) -> Value {
    let mut current = root("1");
    current["itemGeneration"] = generation.into();
    let mut pose = current.clone();
    pose["pose"] = json!([1, 0, 0, 1, 0, 0]);
    let next = if grant {
        json!([current, root("2")])
    } else {
        json!([])
    };
    f.invoke(
        "gesture_sync",
        json!({
            "picture":{"frame":seq*10,"sequence":seq},
            "priorRoots":[current],"priorPoses":[pose],"nextRoots":next
        }),
    )
}

fn start_drag() -> Fixture {
    start_drag_as("mouse", false)
}

fn start_drag_as(device: &'static str, minor: bool) -> Fixture {
    let mut f = Fixture::start(true, device, minor);
    let input = json!({"schema":1,"settings":[],"presets":[],"actions":[],"seats":[],
        "gestures":{"peek":true,"drag":true,"scroll":true}});
    f.invoke(
        "profile_start",
        json!({"platform":"web","saved":null,"text":input.to_string(),"dragContinuity":true}),
    );
    f.event(json!({"type":"prediction_start","presentation":[1280,720]}));
    assert_eq!(
        offer_drag(&mut f, 1, json!([draggable(false), object("2", 0)]))["route"],
        "objects"
    );
    let shown = show_drag(&mut f, 1, 1, true);
    assert_eq!(shown["activeIds"], json!(["1"]));
    f.input("down", 10, 10);
    f.input("move", 20, 20);
    f
}

fn raw(kind: &str) -> Value {
    json!({"type":kind,"pointer":1,"device":"mouse","presentation":[1280,720],
        "logical":[80,90],"at":[80,90],"hit":null,
        "bounds":[{"instanceId":"2","root":"r2","itemGeneration":1,"bounds":[3,4,200,300]}]})
}

fn balanced(r: &Value) {
    assert_eq!(r["capture"], Value::Null, "{r}");
    let effects = r["effects"].as_array().unwrap();
    let inputs: Vec<_> = effects.iter().filter(|e| e["type"] == "input").collect();
    assert_eq!(inputs.len(), 1, "{r}");
    assert_eq!(inputs[0]["action"]["pressed"], false);
    assert!(effects
        .iter()
        .any(|e| e["type"] == "releasePointer" && e["pointer"] == 1));
}

#[test]
fn fresh_drag_layout_reanchors_only_on_real_motion() {
    let mut f = start_drag();
    let old = words(&f.take()["snapshot"]);
    f.input("move", 30, 20);
    assert_eq!(
        offer_drag(&mut f, 3, json!([draggable(true), object("2", 0)]))["route"],
        "objects"
    );
    let reserved = show_drag(&mut f, 2, 2, false);
    assert_eq!(reserved["capture"]["pointer"], 1);
    assert_eq!(reserved["activeIds"], json!(["1"]));
    assert_eq!(reserved["effects"], json!([{"type":"clear"}]));
    assert_eq!(reserved["pendingIds"], json!(["1", "2"]));
    assert_eq!(f.event(raw("move"))["effects"], json!([]));
    assert_eq!(
        f.event(json!({"type":"prediction_current"}))["current"],
        Value::Null
    );
    assert!(f.take().get("snapshot").is_none());
    let confirmed = show_drag(&mut f, 3, 2, true);
    assert_eq!(confirmed["capture"]["generation"], 2);
    assert!(f.take().get("snapshot").is_none());
    let motion = f.event(raw("move"));
    assert_eq!(motion["effects"].as_array().unwrap().len(), 1);
    let sent = &motion["effects"][0];
    assert_eq!(sent["action"], json!({"kind":"move","x":80.0,"y":90.0}));
    f.event(json!({"type":"sent","token":sent["token"],"requestId":4}));
    f.event(json!({"type":"result","requestId":3,"outcome":"ok","hostFrame":30}));
    let data = words(&f.take()["snapshot"]);
    assert_eq!(data[2], old[2] + 1);
    assert_eq!(&data[10..14], &[2, 2, 0, 0]);
    let events = &data[16 + 2 * 28..];
    assert_eq!(&events[2..6], &[1, 0, 1, 2]);
    assert_eq!(f32::from_bits(events[7]), 30.);
    assert_eq!(f32::from_bits(events[9]), 10.);
    assert_eq!(&events[14..18], &[4, 4, 1, 2]);
    balanced(&f.event(raw("up")));
    // Cancel still clears the active visual table, without sending a second release.
    assert_eq!(
        f.event(json!({"type":"cancel"}))["effects"],
        json!([{"type":"clear"}])
    );
}

#[test]
fn lost_transfer_balances_once_and_never_replays_the_release() {
    let cases = [("mouse", false), ("mouse", true), ("touch", true)];
    for ((device, minor), failure) in cases.into_iter().flat_map(|case| {
        [
            "up",
            "cancel",
            "press refused",
            "expiry",
            "second change",
            "lost root",
            "wrong id",
            "wrong root",
            "other group",
            "not held",
            "out of bounds",
            "resize",
            "stale hit",
        ]
        .map(|failure| (case, failure))
    }) {
        let raw = |kind: &str| {
            let mut event = raw(kind);
            event["device"] = device.into();
            event
        };
        let mut f = start_drag_as(device, minor);
        let reserved = show_drag(&mut f, 2, 2, false);
        assert_eq!(reserved["capture"]["pointer"], 1);
        let mut held = draggable(true);
        match failure {
            "wrong id" => held["drag"]["id"] = "different".into(),
            "other group" => held["group"] = "other".into(),
            "not held" => {
                held["drag"]["held"] = false.into();
                held["flags"] = 15.into();
            }
            _ => {}
        }
        let reply = match failure {
            "up" => f.event(raw("up")),
            "cancel" => f.event(json!({"type":"cancel","reason":"accessLost"})),
            "press refused" => f.event(json!({"type":"result","requestId":1,"outcome":"refused","hostFrame":21})),
            "expiry" => {
                f.now = reserved["nextMs"].as_u64().unwrap() as u32 - 1;
                f.event(json!({"type":"tick"}))
            }
            "second change" => show_drag(&mut f,3,3,false),
            "lost root" => f.invoke("gesture_sync",json!({"picture":{"frame":30,"sequence":3},"priorRoots":[],"priorPoses":[],"nextRoots":[]})),
            _ => {
                assert_eq!(offer_drag(&mut f,3,json!([held,object("2",0)]))["route"],"objects");
                if failure == "wrong root" {
                    let mut changed = root("1");
                    changed["itemGeneration"] = 2.into();
                    let mut pose = changed.clone();
                    pose["pose"] = json!([1,0,0,1,0,0]);
                    let mut replacement = changed.clone();
                    replacement["root"] = "other".into();
                    f.invoke("gesture_sync",json!({"picture":{"frame":30,"sequence":3},"priorRoots":[changed],
                        "priorPoses":[pose],"nextRoots":[replacement,root("2")]}))
                } else {
                    let checked = show_drag(&mut f,3,2,true);
                    if matches!(failure,"out of bounds"|"resize"|"stale hit") {
                        assert_eq!(checked["capture"]["generation"],2);
                        let mut event = raw("move");
                        match failure {
                            "resize" => event["presentation"]=json!([100,100]),
                            "stale hit" => event["hit"]=json!({"handle":"h1"}),
                            _ => event["at"]=json!([1280,20]),
                        }
                        f.event(event)
                    } else { checked }
                }
            }
        };
        balanced(&reply);
        let release = &reply["effects"]
            .as_array()
            .unwrap()
            .iter()
            .find(|e| e["type"] == "input")
            .unwrap()["action"];
        if device == "touch" {
            assert_eq!(release["pointer"], "touchGesture", "{failure}");
            assert_eq!(release["cancelled"], true, "{failure}");
        } else {
            assert!(release.get("pointer").is_none(), "{failure}");
            assert!(release.get("cancelled").is_none(), "{failure}");
        }
        assert_eq!(f.event(raw("up"))["effects"], json!([]), "{failure}");
    }
}

#[test]
fn continuity_metadata_requires_negotiation_and_unambiguous_permissions() {
    let mut f = Fixture::new(false);
    assert_eq!(
        offer_drag(&mut f, 2, json!([draggable(false)]))["route"],
        "ignored"
    );
    let mut f = start_drag();
    for (field, value) in [
        ("drag", Value::Null),
        ("drag", json!({"id":"","held":true})),
        ("drag", json!({"id":"d1","held":true,"extra":0})),
        ("drag", json!({"id":"d1","held":1})),
        ("flags", 15.into()),
        ("group", Value::Null),
    ] {
        let mut bad = draggable(true);
        bad[field] = value;
        assert_eq!(offer_drag(&mut f, 2, json!([bad]))["route"], "ignored");
    }
    let mut duplicate = object("3", 15);
    duplicate["group"] = "g".into();
    duplicate["drag"] = draggable(false)["drag"].clone();
    assert_eq!(
        offer_drag(&mut f, 2, json!([draggable(true), duplicate]))["route"],
        "ignored"
    );
}

#[test]
fn another_advancing_writable_root_disqualifies_the_entire_transfer() {
    let mut f = start_drag();
    let other = object("3", 15);
    let rows = json!([draggable(false), other, object("2", 0)]);
    assert_eq!(offer_drag(&mut f, 2, rows)["route"], "objects");
    let mut first = root("1");
    first["pose"] = json!([1, 0, 0, 1, 0, 0]);
    let granted = f.invoke(
        "gesture_sync",
        json!({
            "picture":{"frame":20,"sequence":2},"priorRoots":[root("1")],"priorPoses":[first],
            "nextRoots":[root("1"),root("3"),root("2")]
        }),
    );
    assert_eq!(granted["capture"]["generation"], 1);
    assert_eq!(granted["activeIds"], json!(["1", "3"]));

    let mut advanced = vec![root("1"), root("3")];
    for row in &mut advanced {
        row["itemGeneration"] = 2.into();
    }
    let mut poses = advanced.clone();
    for row in &mut poses {
        row["pose"] = json!([1, 0, 0, 1, 0, 0]);
    }
    let canceled = f.invoke("gesture_sync", json!({
        "picture":{"frame":30,"sequence":3},"priorRoots":advanced,"priorPoses":poses,"nextRoots":[]
    }));
    balanced(&canceled);
    let later = json!([draggable(true), object("2", 0)]);
    assert_eq!(offer_drag(&mut f, 4, later)["route"], "objects");
    let shown = show_drag(&mut f, 4, 2, true);
    assert_eq!(shown["activeIds"], json!(["1"]));
    assert!(shown["capture"].is_null());
    for kind in ["move", "up"] {
        assert_eq!(f.event(raw(kind))["effects"], json!([]));
    }
}

/// Pictures `(frame, sequence)` with the one the client saw last, then late records
/// `(frame, bits)`: what the predictor is told of them.
fn told(last: (u32, u32), records: &[(u32, u32)]) -> Vec<(u32, u32, u32)> {
    let mut f = Fixture::new(false);
    f.input("down", 10, 10);
    words(&f.take()["snapshot"]);
    f.input("move", 20, 20);
    f.take();
    let show = |f: &mut Fixture, frame: u32, sequence: u32| {
        let mut pose = root("1");
        pose["pose"] = json!([1, 0, 0, 1, 0, 0]);
        let roots = json!([root("1")]);
        let r = f.invoke(
            "gesture_sync",
            json!({"picture":{"frame":frame,"sequence":sequence},"priorRoots":roots,"priorPoses":[pose],
            "nextRoots":roots,"recentRoots":roots,"recentPoses":[pose]}),
        );
        assert_eq!(r["capture"]["pointer"], 1, "{r}");
    };
    let report = |f: &mut Fixture, seq: u32, frame: u32, bits: u32| {
        let mut card = object("1", 15);
        card["bits"] = bits.into();
        let text = json!({"type":"objects","frame":frame,"viewGeneration":1,"sequence":seq,"objects":[card]});
        f.invoke("profile_route", json!({"text":text.to_string()}));
        show(f, last.0, last.1);
    };
    show(&mut f, 20, 2);
    show(&mut f, last.0, last.1);
    for (seq, (frame, bits)) in (2..).zip(records) {
        report(&mut f, seq, *frame, *bits);
    }
    f.input("move", 20, 10);
    let data = words(&f.take()["snapshot"]);
    let at = 16 + 28 * data[10] as usize + 12 * data[11] as usize + 6 * data[12] as usize;
    data[at..]
        .chunks_exact(6)
        .map(|row| (row[0], row[1], row[5]))
        .collect()
}

#[test]
fn late_records_keep_their_own_frame_and_bits() {
    // Pictures 30 and 40 were replaced before the client looked.
    assert_eq!(
        told((50, 5), &[(30, 1), (40, 2), (40, 2), (50, 3)]),
        [(2, 30, 1), (3, 40, 2), (5, 50, 3)]
    );
    // The number of picture 20 is free, as nothing was told of it. All three find room.
    assert_eq!(
        told((50, 4), &[(30, 1), (40, 2), (50, 3)]),
        [(2, 30, 1), (3, 40, 2), (4, 50, 3)]
    );
    // One free number for two pictures.
    assert_eq!(
        told((50, 3), &[(30, 1), (40, 2), (50, 3)]),
        [(2, 30, 1), (3, 50, 3)]
    );
}

#[test]
fn a_grant_without_a_gesture_uses_no_number() {
    let mut f = Fixture::new(false);
    let show = |f: &mut Fixture, frame: u32, sequence: u32| {
        let mut pose = root("1");
        pose["pose"] = json!([1, 0, 0, 1, 0, 0]);
        let roots = json!([root("1")]);
        f.invoke(
            "gesture_sync",
            json!({"picture":{"frame":frame,"sequence":sequence},"priorRoots":roots,"priorPoses":[pose],
            "nextRoots":roots,"recentRoots":roots,"recentPoses":[pose]}),
        );
    };
    let report = |f: &mut Fixture, seq: u32, frame: u32, bits: u32, shown: (u32, u32)| {
        let mut card = object("1", 15);
        card["bits"] = bits.into();
        let text = json!({"type":"objects","frame":frame,"viewGeneration":1,"sequence":seq,"objects":[card]});
        f.invoke("profile_route", json!({"text":text.to_string()}));
        show(f, shown.0, shown.1);
    };
    // A gesture that is over, then a grant that nothing is told of.
    f.input("down", 10, 10);
    f.input("move", 20, 20);
    f.input("up", 20, 20);
    job(&mut f);
    f.apply(&[]);
    show(&mut f, 20, 2);
    report(&mut f, 2, 20, 1, (20, 2));
    f.input("down", 10, 10);
    f.input("move", 20, 20);
    job(&mut f);
    show(&mut f, 40, 3);
    report(&mut f, 3, 30, 99, (40, 3));
    report(&mut f, 4, 40, 100, (40, 3));
    f.input("move", 20, 10);
    let data = words(&f.take()["snapshot"]);
    let at = 16 + 28 * data[10] as usize + 12 * data[11] as usize + 6 * data[12] as usize;
    let rows: Vec<_> = data[at..]
        .chunks_exact(6)
        .map(|row| (row[0], row[1], row[5]))
        .collect();
    assert_eq!(rows, [(2, 30, 99), (3, 40, 100)]);
}

#[test]
fn predicted_touch_uses_the_applied_host_pose() {
    // Picks from the receiver's binary32 composition with the actual pose,
    // which differs from the exact-frame grant within its pose tolerance.
    fn sample(f: &mut Fixture, kind: &str, x: u32, local: Value, mapped: Value) -> Value {
        let result = f.event(json!({"type":kind,"pointer":1,"device":"touch","presentation":[1280,720],
            "bounds":[],"logical":[x,10],"at":[x,10],"hit":{"handle":"h1","drawn":[x,10],"local":local,"mapped":mapped}}));
        for effect in result["effects"].as_array().unwrap() {
            if effect["type"] == "input" {
                f.request += 1;
                f.event(json!({"type":"sent","token":effect["token"],"requestId":f.request}));
            }
        }
        assert_eq!(result["capture"]["pointer"], 1, "{result}");
        result
    }
    let mut actions = Vec::new();
    for (predict, recent) in [(false, true), (true, true), (true, false)] {
        let mut f = Fixture::start(false, "touch", true);
        if !predict {
            f.event(json!({"type":"prediction_stop"}));
        }
        let card = object("1", 15);
        let text =
            json!({"type":"objects","frame":20,"viewGeneration":1,"sequence":2,"objects":[card]});
        f.invoke("profile_route", json!({"text":text.to_string()}));
        let mut actual = root("1");
        actual["pose"] = json!([1.00005, 0, 0, 0.99995, 0.01, -0.01]);
        let mut sync = json!({"picture":{"frame":20,"sequence":2},"priorRoots":[root("1")],
            "priorPoses":[actual],"nextRoots":[root("1")]});
        if recent {
            sync["recentPoses"] = json!([actual]);
        }
        f.invoke("gesture_sync", sync);
        sample(
            &mut f,
            "down",
            10,
            json!([9.989501953125, 10.01050090789795]),
            json!([10.000000953674316, 10]),
        );
        sample(
            &mut f,
            "move",
            20,
            json!([19.989002227783203, 10.01050090789795]),
            json!([20, 10]),
        );
        let (local, mapped) = if predict {
            assert!(f.take().get("snapshot").is_some());
            assert_eq!(f.apply(&[1])["effects"][0]["rows"][0]["pose"], card["pose"]);
            (
                json!([-49.00755310058594, 10.01050090789795]),
                json!([-49.000003814697266, 10]),
            )
        } else {
            (
                json!([10.978954315185547, 10.021002769470215]),
                json!([10.989502906799316, 10.010501861572266]),
            )
        };
        let moved = sample(&mut f, "move", 21, local, mapped);
        actions.push(moved["effects"][0]["action"].clone());
    }
    assert_eq!(
        actions,
        vec![
            json!({"kind":"move","pointer":"touchGesture","x":10.989502906799316,"y":10.010501861572266});
            3
        ]
    );

    // A host with gestures treats a hold past its deadline as a peek even
    // before the tick. Both motion and release must use the ordinary point.
    let mut actions = Vec::new();
    for kind in ["move", "up"] {
        let mut f = Fixture::start(false, "touch", true);
        f.invoke(
            "host_settings",
            json!({"values":{},"gestures":{"oneTapActs":false,
            "releaseClearsFocus":false,"returnsCanceled":false,"peekLift":0,"dragLift":0}}),
        );
        f.input("down", 80, 80);
        assert!(f.take().get("snapshot").is_some());
        assert_eq!(
            f.apply(&[1])["effects"][0]["rows"][0]["drawn"],
            json!([1, 0, 0, 1, 70, 0])
        );
        f.now += 120;
        let reply = f.input(kind, 84, 14);
        actions.push(
            reply["effects"]
                .as_array()
                .unwrap()
                .iter()
                .find(|e| e["type"] == "input")
                .unwrap()["action"]
                .clone(),
        );
    }
    assert_eq!(
        actions,
        vec![json!({"kind":"move","pointer":"touchGesture","x":84.0,"y":10.0}); 2]
    );
}

#[test]
fn predicted_regrab_keeps_the_ordinary_drag_grab() {
    fn after_release(predicted: bool) -> Fixture {
        let mut f = Fixture::start(false, "touch", true);
        if !predicted {
            f.event(json!({"type":"prediction_stop"}));
        }
        f.input("down", 10, 10);
        f.input("move", 20, 20);
        f.input("up", 20, 10);
        if predicted {
            assert!(f.take().get("snapshot").is_some());
            assert_eq!(
                f.apply(&[1])["effects"][0]["rows"][0]["drawn"],
                json!([1, 0, 0, 1, 70, 0])
            );
        }
        f
    }
    for predicted in [false, true] {
        let mut f = after_release(predicted);
        f.input("down", 80, if predicted { 10 } else { 80 });
        let started = f.input("move", 90, 90);
        let moved = f.input("move", 60, 50);
        assert_eq!(
            started["effects"][0]["action"],
            json!({"kind":"button","button":"left","pointer":"touchGesture","pressed":true,"x":80.0,"y":10.0})
        );
        assert_eq!(
            started["effects"][1]["action"],
            json!({"kind":"move","pointer":"touchGesture","x":90.0,"y":10.0})
        );
        assert_eq!(
            moved["effects"][0]["action"],
            json!({"kind":"move","pointer":"touchGesture","x":50.0,"y":10.0})
        );
        assert_eq!(moved["capture"]["pointer"], 1);
    }
    // Regrabbing a prediction must also hover and tap at the ordinary point.
    for predicted in [false, true] {
        let mut f = after_release(predicted);
        f.input("down", 80, if predicted { 10 } else { 80 });
        f.now += 120;
        let peek = f.event(json!({"type":"tick"}));
        f.request += 1;
        f.event(json!({"type":"sent","token":peek["effects"][0]["token"],"requestId":f.request}));
        f.input("up", 80, 80);
        if predicted {
            assert!(f.take().get("snapshot").is_some());
            assert_eq!(
                f.apply(&[1])["effects"][0]["rows"][0]["drawn"],
                json!([1, 0, 0, 1, 70, 0])
            );
        }
        f.input("down", 80, if predicted { 10 } else { 80 });
        let tap = f.input("up", 80, 80);
        let actions: Vec<_> = peek["effects"]
            .as_array()
            .unwrap()
            .iter()
            .chain(tap["effects"].as_array().unwrap())
            .filter(|e| e["type"] == "input")
            .map(|e| e["action"].clone())
            .collect();
        assert_eq!(
            actions,
            vec![
                json!({"kind":"move","pointer":"touchGesture","x":80.0,"y":10.0}),
                json!({"kind":"button","button":"left","pointer":"touchGesture","pressed":true,"x":80.0,"y":10.0}),
                json!({"kind":"button","button":"left","pointer":"touchGesture","pressed":false,"x":80.0,"y":10.0}),
            ],
            "prediction {predicted}"
        );
    }
    // Outside the ordinary local bounds there is no matching B grab.
    let mut f = after_release(true);
    f.input("down", 220, 150);
    let started = f.input("move", 230, 230);
    assert_eq!(started["effects"][0]["action"]["x"], json!(150.0));
    assert_eq!(f.input("move", 220, 140)["capture"]["pointer"], 1);

    // The ordinary grab is inside the card but outside the presentation.
    // A later valid move must cancel before sending a press at that point.
    let mut f = Fixture::start(false, "touch", true);
    let mut card = object("1", 15);
    card["bounds"] = json!([-100, 0, 300, 200]);
    card["focus"] = json!([100, 0]);
    f.grant_table(2, 20, 2, vec![card], vec![root("1")]);
    f.input("down", 10, 10);
    f.input("up", 10, 10);
    assert!(f.take().get("snapshot").is_some());
    f.apply(&[1]);
    f.input("down", 80, 10);
    let rejected = f.input("move", 110, 10);
    assert!(rejected["capture"].is_null(), "{rejected}");
    assert!(rejected["effects"]
        .as_array()
        .unwrap()
        .iter()
        .all(|e| e["type"] != "input"));
}
