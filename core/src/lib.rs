//! Shared policy for the native and web Couch Client shells.
#![forbid(unsafe_code)]

mod health;
mod metrics;
mod schema;
mod session;
mod settings;

pub use metrics::Footprint;
use metrics::{Caps, Metrics, MetricsSession};
use schema::{parse_presets, parse_settings, Format};
use serde_json::{json, Map, Value};
#[cfg(feature = "guest")]
pub use session::guest;
use settings::SettingsSession;

type CoreResult = Result<Value, &'static str>;

pub(crate) fn required<'a>(
    input: &'a Map<String, Value>,
    key: &str,
) -> Result<&'a Value, &'static str> {
    input.get(key).ok_or("invalid_input")
}

fn dispatch(input: &str, handler: impl FnOnce(&Map<String, Value>) -> CoreResult) -> String {
    let result = serde_json::from_str::<Value>(input)
        .map_err(|_| "invalid_json")
        .and_then(|input| handler(input.as_object().ok_or("invalid_input")?));
    match result {
        Ok(response) => response.to_string(),
        Err(code) => json!({"error": code}).to_string(),
    }
}

/// Separate entry point for the optional browser validator. It has no session state.
#[cfg(feature = "guest")]
pub fn guest_call(method: &str, input: &str) -> String {
    dispatch(input, |args| guest::call(method, args))
}

/// Stateless JSON calls, as specified by the core contract.
pub fn call(method: &str, input: &str) -> String {
    dispatch(input, |input| match method {
        #[cfg(feature = "guest")]
        "guest_preflight" | "guest_snapshot" | "guest_batch" => guest::call(method, input),
        "validate_settings" => {
            let format = Format::parse(required(input, "format")?);
            let schema = required(input, "settings")?;
            let valid = format
                .and_then(|format| parse_settings(schema, format))
                .is_some();
            Ok(json!({"ok": valid}))
        }
        "validate_presets" => {
            let schema = required(input, "settings")?;
            let presets = required(input, "presets")?;
            let valid = parse_settings(schema, Format::Three)
                .and_then(|items| parse_presets(presets, &items))
                .is_some();
            Ok(json!({"ok": valid}))
        }
        "resolve" => Ok(SettingsSession::start(input)?.resolved()),
        "session_players" => session::players::call(input),
        #[cfg(not(target_arch = "wasm32"))]
        "pairing_certificate" | "pairing_prefix" => session::pairing::native_call(method, input),
        _ => Err("unknown_method"),
    })
}

/// One handle per session. The shell owns storage and lifecycle.
#[derive(Default)]
pub struct Session {
    control: session::Control,
    pairing: Option<Box<session::pairing::Pairing>>,
    profile: Option<session::profile::Profile>,
    settings: Option<SettingsSession>,
    metrics: MetricsSession,
    health_hints: health::Hints,
}

impl Session {
    pub fn new() -> Self {
        Self::default()
    }

    /// Report retained metric capacity and live entries.
    pub fn footprint(&self) -> Footprint {
        self.metrics.footprint()
    }

    /// Stateful JSON calls, as specified by the core contract.
    pub fn call(&mut self, method: &str, input: &str) -> String {
        dispatch(input, |input| match method {
            "session_start" | "session_event" => self.control.call(method, input),
            "pairing_start" | "pairing_event" => session::pairing::call(&mut self.pairing, method, input),
            "profile_start" => {
                let (profile, settings, reply) = session::profile::start(input)?;
                self.profile = Some(profile);
                self.settings = Some(settings);
                self.health_hints.clear();
                Ok(reply)
            }
            "profile_choices" | "profile_select" | "movement_update" | "movement_check"
            | "profile_clear" | "profile_route" | "profile_same" | "gesture_same"
            | "gesture_sync" | "gesture_event" => self
                .profile
                .as_mut()
                .ok_or("profile_not_started")?
                .call(method, input),
            "settings_start" => {
                let settings = SettingsSession::start(input)?;
                self.profile = None;
                let state = settings.state();
                self.settings = Some(settings);
                self.health_hints.clear();
                Ok(state)
            }
            // Only a profile's settings take the host's record.
            "host_settings" => match (&mut self.profile, &mut self.settings) {
                (Some(profile), Some(settings)) => profile.host_settings(settings, input),
                _ => Err("profile_not_started"),
            },
            "settings_state" | "change" | "apply_preset" | "apply_health_fix"
            | "begin_reconnect" => self
                .settings
                .as_mut()
                .ok_or("settings_not_started")?
                .call(method, input),
            "metrics_start" | "metrics_stop" | "report_frame" | "track_ping" | "report_ping"
            | "report_tap" | "footprint" => self.metrics.call(method, input),
            "metrics_snapshot" => {
                let (metrics, caps) = self.metrics.snapshot(input)?;
                Ok(json!({
                    "ok": true,
                    "fps": metrics.fps,
                    "network": metrics.network,
                    "game": metrics.game,
                    "input": metrics.input,
                    "health": self.rank_health(&metrics, caps),
                }))
            }
            "set_health_hints" => {
                let hints = serde_json::from_value(required(input, "hints")?.clone())
                    .map_err(|_| "invalid_input")?;
                self.health_hints = hints;
                Ok(json!({"ok": true}))
            }
            "rank_health" => {
                let metrics = Metrics::parse(input)?;
                let caps = Caps::parse(required(input, "caps")?)?;
                Ok(json!({"ok": true, "health": self.rank_health(&metrics, caps)}))
            }
            _ => Err("unknown_method"),
        })
    }

    fn rank_health(&self, metrics: &Metrics, caps: Caps) -> health::Health {
        health::rank(metrics, caps, self.settings.as_ref(), &self.health_hints)
    }
}
