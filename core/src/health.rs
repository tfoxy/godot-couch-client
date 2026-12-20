//! Shared health calculation for metrics snapshots.

use crate::metrics::{
    fps_good_bound, Caps, LatencyBounds, Metric, Metrics, State, INPUT_BOUNDS, RTT_BOUNDS,
};
use crate::settings::SettingsSession;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum MetricId {
    Fps,
    Network,
    Game,
    Input,
}

pub(crate) type Hints = BTreeMap<MetricId, Vec<String>>;

impl MetricId {
    fn reason(self) -> &'static str {
        match self {
            Self::Fps => "fps",
            Self::Network => "network",
            Self::Game => "game",
            Self::Input => "input",
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Level {
    Unknown,
    Good,
    Warn,
    Bad,
}

impl From<State> for Level {
    fn from(state: State) -> Self {
        match state {
            State::Measuring | State::Ready => Self::Unknown,
            State::Good => Self::Good,
            State::Warn => Self::Warn,
            State::Bad => Self::Bad,
        }
    }
}

#[derive(Serialize)]
pub(crate) struct Health {
    pub(crate) link: Option<MetricId>,
    pub(crate) level: Level,
    pub(crate) reason: &'static str,
    pub(crate) fix_ids: Vec<String>,
}

struct Rank {
    id: MetricId,
    level: Level,
    miss: f64,
}

impl Rank {
    fn fps(metric: Metric, caps: Caps) -> Self {
        let (level, miss) = match (metric.value, caps.minimum) {
            (Some(value), Some(cap)) => {
                let level = Level::from(metric.state);
                let bound = fps_good_bound(cap);
                let miss = if level > Level::Good {
                    (bound - value) / bound
                } else {
                    0.0
                };
                (level, miss)
            }
            _ => (Level::Unknown, 0.0),
        };
        Self {
            id: MetricId::Fps,
            level,
            miss,
        }
    }

    fn latency(id: MetricId, metric: Metric, bounds: LatencyBounds) -> Self {
        let value = if metric.n >= 20 {
            metric.p95.or(metric.p50)
        } else if metric.n >= 3 {
            metric.p50
        } else {
            None
        };
        let (level, miss) = match value {
            Some(value) => {
                let level = Level::from(bounds.grade(value));
                let miss = (value - bounds.good) / bounds.good;
                (level, miss)
            }
            None => (Level::Unknown, 0.0),
        };
        Self { id, level, miss }
    }

    fn outranks(&self, other: &Self) -> bool {
        let tolerance = 1e-9 * 1.0_f64.max(self.miss.abs()).max(other.miss.abs());
        self.level > other.level
            || (self.level == other.level && self.miss - other.miss > tolerance)
    }

    fn issue(&self, settings: Option<&SettingsSession>, hints: &Hints) -> Health {
        let fix_ids = settings
            .zip(hints.get(&self.id))
            .map_or_else(Vec::new, |(settings, ids)| settings.health_fix_ids(ids));
        Health {
            link: (self.id != MetricId::Input).then_some(self.id),
            level: self.level,
            reason: self.id.reason(),
            fix_ids,
        }
    }
}

/// Choose a diagnosis in strip order, using p95 for latency once available.
pub(crate) fn rank(
    metrics: &Metrics,
    caps: Caps,
    settings: Option<&SettingsSession>,
    hints: &Hints,
) -> Health {
    let candidates = [
        Rank::fps(metrics.fps, caps),
        Rank::latency(MetricId::Network, metrics.network, RTT_BOUNDS),
        Rank::latency(MetricId::Game, metrics.game, RTT_BOUNDS),
    ];
    let input = Rank::latency(MetricId::Input, metrics.input, INPUT_BOUNDS);

    let mut worst: Option<&Rank> = None;
    for candidate in &candidates {
        if candidate.level > Level::Good && worst.is_none_or(|other| candidate.outranks(other)) {
            worst = Some(candidate);
        }
    }
    if let Some(worst) = worst {
        return worst.issue(settings, hints);
    }
    if input.level > Level::Good {
        return input.issue(settings, hints);
    }

    let healthy = input.level == Level::Good
        || candidates
            .iter()
            .any(|candidate| candidate.level == Level::Good);
    Health {
        link: None,
        level: if healthy { Level::Good } else { Level::Unknown },
        reason: if healthy { "healthy" } else { "unavailable" },
        fix_ids: Vec::new(),
    }
}
