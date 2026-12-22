//! Exercise prediction through the same JSON control surface as both shells.
use couch_client_core::{call, Session};
use serde_json::{json, Value};

struct Fixture {
    session: Session,
    request: u32,
    now: u32,
    bounds: Value,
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
        let mut f = Self {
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
        let message = json!({"type":"objects","frame":seq*10,"viewGeneration":1,"sequence":seq,"objects":objects});
        let queued = self.invoke("profile_route", json!({"text":message.to_string()}));
        assert_eq!(queued["route"], "objects");
        let mut pose = root("1");
        pose["pose"] = json!([1, 0, 0, 1, 0, 0]);
        self.invoke(
            "gesture_sync",
            json!({"picture":{"frame":seq*10,"sequence":seq},
            "priorRoots":[root("1")],"priorPoses":[pose],"nextRoots":next}),
        )
    }

    fn event(&mut self, event: Value) -> Value {
        self.invoke("gesture_event", json!({"event":event}))
    }

    fn input(&mut self, kind: &str, x: u32, mapped: u32) -> Value {
        let result = self.event(
            json!({"type":kind,"pointer":1,"device":"mouse","bounds":self.bounds,"logical":[x,10],"at":[x,10],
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
        assert_eq!(reply["predictionFallback"], true, "{failure}");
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
fn evidence_overflow_disables_prediction_and_preserves_normal_input() {
    let mut f = Fixture::new(false);
    f.input("down", 10, 10);
    let mut failures = 0;
    for _ in 0..66 {
        let r = f.input("move", 20, if f.request == 1 { 20 } else { 10 });
        if r["predictionFallback"] == true {
            failures += 1;
        }
        assert_eq!(r["capture"]["pointer"], 1);
    }
    assert_eq!(failures, 1);
    f.input("up", 20, 10);
    assert_eq!(f.request, 68);
    assert!(f.take().get("snapshot").is_none());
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
        let data = words(&f.take()["snapshot"]);
        let offset = 16 + 28 * data[10] as usize + 3 * 12;
        assert_eq!(data[11], 4);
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
        let r = match change {
            "between samples" => {
                f.bounds[0]["bounds"][0] = 11.into();
                f.input("move", 30, 20)
            }
            "before submit" => {
                f.bounds[0]["bounds"][0] = 11.into();
                f.take()
            }
            _ => f.grant(2, false, true),
        };
        assert_eq!(r["predictionFallback"], true, "{change}");
        assert_eq!(r["capture"]["pointer"], 1);
        assert!(r.get("snapshot").is_none());
        let restore = f.event(json!({"type":"prediction_stop"}));
        assert_eq!(restore["effects"][0]["rows"][0]["handle"], "h1");
        let x = if change == "between samples" { 30 } else { 20 };
        f.input("up", x, 10);
        assert_eq!(f.request, if change == "between samples" { 4 } else { 3 });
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
        let failure = f.event(json!({"type":"prediction_take","bounds":[]}));
        assert_eq!(failure["predictionFallback"], true);
        assert!(failure.get("snapshot").is_none());
    }
}

#[test]
fn generation_change_cannot_mask_overflow_on_cancel() {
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
    assert_eq!(result["predictionFallback"], true);
    assert_eq!(f.request, 64);
}
