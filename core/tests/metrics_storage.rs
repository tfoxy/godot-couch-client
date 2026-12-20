use couch_client_core::{Footprint, Session};
use serde_json::{json, Value};

const FRAME_CAPACITY: usize = 1024;
const CAPACITY: usize = FRAME_CAPACITY + 16 + 4 * 50;

fn invoke(session: &mut Session, method: &str, input: Value) -> Value {
    serde_json::from_str(&session.call(method, &input.to_string())).unwrap()
}

fn ok(session: &mut Session, method: &str, input: Value) {
    assert_eq!(
        invoke(session, method, input),
        json!({"ok":true}),
        "{method}"
    );
}

fn start(session: &mut Session) {
    ok(
        session,
        "metrics_start",
        json!({"run":1,"t_us":0,"frame_basis":"presented"}),
    );
}

fn snapshot(session: &mut Session, t_us: u64) -> Value {
    invoke(
        session,
        "metrics_snapshot",
        json!({"run":1,"t_us":t_us,"caps":{"display":null,"client":null,"host":null},"idle":false}),
    )
}

#[test]
fn lazy_storage_stays_bounded_under_ten_thousand_mixed_samples() {
    let mut session = Session::new();
    assert_eq!(session.footprint(), Footprint::default());
    start(&mut session);
    assert_eq!(
        session.footprint(),
        Footprint {
            buffers: CAPACITY,
            retained: 0,
        }
    );

    // All four latency pools and the FPS ring saturate inside their time
    // windows. Matched pings release the corresponding tracked entries.
    for i in 1u64..=10_000 {
        let t_us = 100_000 + i * 1_000;
        ok(
            &mut session,
            "report_frame",
            json!({"run":1,"t_us":t_us,"frame_id":i,"basis":"presented"}),
        );
        let basis = if i % 2 == 0 { "estimate" } else { "presented" };
        ok(
            &mut session,
            "report_tap",
            json!({"run":1,"t_us":t_us,"tap_us":t_us-60_000,"basis":basis}),
        );
        for (variant, rtt_ms) in [("plain", 40), ("main", 70)] {
            ok(
                &mut session,
                "track_ping",
                json!({"run":1,"t_us":t_us,"tick":i,"variant":variant}),
            );
            ok(
                &mut session,
                "report_ping",
                json!({"run":1,"t_us":t_us,"tick":i,"variant":variant,"rtt_ms":rtt_ms}),
            );
        }
        if i % 1000 == 0 {
            let footprint = session.footprint();
            assert_eq!(footprint.buffers, CAPACITY);
            assert!(footprint.retained <= CAPACITY);
        }
    }
    assert_eq!(session.footprint().retained, FRAME_CAPACITY + 4 * 50);
    for tick in 10_001..=10_017 {
        ok(
            &mut session,
            "track_ping",
            json!({"run":1,"t_us":10_100_000,"tick":tick,"variant":"plain"}),
        );
    }
    assert_eq!(
        session.footprint(),
        Footprint {
            buffers: CAPACITY,
            retained: CAPACITY,
        }
    );

    let measured = snapshot(&mut session, 10_100_000);
    assert_eq!(measured["fps"]["n"], FRAME_CAPACITY);
    assert_eq!(measured["network"]["n"], 50);
    assert_eq!(measured["game"]["n"], 50);
    assert_eq!(measured["input"]["n"], 50);
    assert_eq!(measured["input"]["basis"], "presented");

    ok(&mut session, "metrics_stop", json!({"run":1}));
    assert_eq!(session.footprint(), Footprint::default());
    ok(
        &mut session,
        "report_ping",
        json!({"run":1,"t_us":10_200_000,"tick":10_017,"variant":"plain","rtt_ms":40}),
    );
    assert_eq!(session.footprint(), Footprint::default());

    start(&mut session);
    assert_eq!(session.footprint().retained, 0);
    drop(session);
    // A new handle owns no buffers; a stopped or freed run cannot lend its
    // sample storage to a later session.
    assert_eq!(Session::new().footprint(), Footprint::default());
}

#[test]
fn invalid_metric_edits_leave_active_run_intact() {
    let mut session = Session::new();
    start(&mut session);
    ok(
        &mut session,
        "report_frame",
        json!({"run":1,"t_us":250_000,"frame_id":1,"basis":"presented"}),
    );
    let before = session.footprint();
    for (method, input) in [
        (
            "metrics_start",
            json!({"run":2,"t_us":0,"frame_basis":"probe"}),
        ),
        (
            "report_frame",
            json!({"run":1,"t_us":500_000,"frame_id":1.5,"basis":"presented"}),
        ),
        (
            "report_tap",
            json!({"run":1,"t_us":500_000,"tap_us":600_000,"basis":"estimate"}),
        ),
        (
            "report_ping",
            json!({"run":1,"t_us":500_000,"tick":2,"variant":"plain","rtt_ms":-1}),
        ),
        (
            "track_ping",
            json!({"run":1,"t_us":500_000,"tick":2,"variant":"invalid"}),
        ),
        (
            "metrics_snapshot",
            json!({"run":1,"t_us":200_000,"caps":{"display":60,"client":null,"host":null},"idle":false}),
        ),
        (
            "metrics_snapshot",
            json!({"run":1,"t_us":500_000,"caps":{"display":0,"client":null,"host":null},"idle":false}),
        ),
    ] {
        assert_eq!(
            invoke(&mut session, method, input),
            json!({"error":"invalid_input"}),
            "{method}"
        );
        assert_eq!(session.footprint(), before);
    }
    assert_eq!(snapshot(&mut session, 250_000)["fps"]["n"], 1);
}
