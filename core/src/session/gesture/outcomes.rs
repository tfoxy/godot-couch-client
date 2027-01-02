//! Input identity is independent of optional input-echo diagnostics. The
//! control handle owns request IDs. Bind each action before the socket send.
use super::{number, Value, VecDeque, LIMIT};
use serde_json::json;

#[derive(Default)]
pub(super) struct Outcomes {
    pub(super) token: u32,
    pub(super) gesture: u32,
    // The profile has a minor, so touches carry pointer marks.
    pub(super) marks: bool,
    pub(super) prediction: Option<Box<super::prediction::Prediction>>,
    last_request: u32,
    displayed: Option<u32>,
    edges: VecDeque<Edge>,
    pictures: VecDeque<(u32, u32)>,
    settled: Vec<Value>,
}

struct Edge {
    gesture: u32,
    token: u32,
    request: Option<u32>,
    after: Option<u32>,
    handle: String,
    generation: u32,
    kind: &'static str,
    reply: Option<(u32, String)>,
}

impl Outcomes {
    pub fn at_rest(&self) -> bool {
        self.prediction.is_none() && self.edges.is_empty() && self.settled.is_empty()
    }

    pub fn begin(&mut self) {
        self.gesture = self.gesture.saturating_add(1);
        if let Some(p) = &mut self.prediction {
            p.begin();
        }
    }

    pub fn input(
        &mut self,
        effects: &mut Vec<Value>,
        handle: &str,
        generation: u32,
        kind: &'static str,
        action: Value,
    ) {
        self.token = self.token.saturating_add(1);
        effects.push(json!({"type":"input","token":self.token,"action":action}));
        if self.edges.len() == LIMIT {
            // The control path enforces in-flight capacity separately. A full
            // prediction window loses only evidence, never an input edge.
            self.clear();
        }
        self.edges.push_back(Edge {
            gesture: self.gesture,
            token: self.token,
            request: None,
            after: self.displayed,
            handle: handle.to_owned(),
            generation,
            kind,
            reply: None,
        });
    }

    pub fn sent(&mut self, event: &Value) -> Result<(), &'static str> {
        let token = number(&event["token"])
            .filter(|v| *v > 0 && *v <= self.token)
            .ok_or("invalid_input")?;
        let request = number(&event["requestId"])
            .filter(|v| *v > self.last_request)
            .ok_or("invalid_input")?;
        if let Some(edge) = self.edges.iter_mut().find(|e| e.token == token) {
            if edge.request.is_some() {
                return Err("invalid_input");
            }
            edge.request = Some(request);
        }
        if let Some(p) = &mut self.prediction {
            p.sent(token, request);
        }
        self.last_request = request;
        Ok(())
    }

    pub fn result(&mut self, event: &Value) -> Result<(), &'static str> {
        let request = number(&event["requestId"])
            .filter(|v| *v > 0)
            .ok_or("invalid_input")?;
        let frame = number(&event["hostFrame"]).ok_or("invalid_input")?;
        let Some(outcome @ ("ok" | "refused" | "accessDenied")) = event["outcome"].as_str() else {
            return Err("invalid_input");
        };
        if let Some(p) = &mut self.prediction {
            p.result(request, frame, outcome);
        }
        let Some(index) = self
            .edges
            .iter()
            .position(|e| e.request == Some(request) && e.reply.is_none())
        else {
            return Ok(());
        };
        if frame >= u32::MAX - 1 {
            self.edges.remove(index);
        } else {
            self.edges[index].reply = Some((frame, outcome.to_owned()));
            self.reconcile();
        }
        Ok(())
    }

    pub fn picture(&mut self, frame: u32, sequence: u32) {
        self.displayed = Some(sequence);
        if self.edges.is_empty() {
            return;
        }
        if self.pictures.len() == LIMIT {
            self.pictures.pop_front();
        }
        self.pictures.push_back((frame, sequence));
        self.reconcile();
    }

    fn reconcile(&mut self) {
        self.edges.retain(|edge| {
            let Some((host_frame, outcome)) = &edge.reply else {
                return true;
            };
            if let Some((frame, sequence)) = self
                .pictures
                .iter()
                .find(|(f, s)| *f == host_frame + 1 && edge.after.is_none_or(|prior| *s > prior))
            {
                self.settled
                    .push(json!({"gesture":edge.gesture, "requestId":edge.request,
                    "handle":edge.handle,"generation":edge.generation,"edge":edge.kind,
                    "outcome":outcome,"hostFrame":host_frame,"frame":frame,"sequence":sequence}));
                return false;
            }
            self.pictures
                .back()
                .is_none_or(|(last, _)| *last <= host_frame + 1)
        });
    }

    pub fn drain(&mut self, reply: &mut Value) {
        if !self.settled.is_empty() {
            reply["settled"] = Value::Array(std::mem::take(&mut self.settled));
        }
    }

    pub fn clear(&mut self) {
        self.pictures.clear();
        self.edges.clear();
        self.settled.clear();
    }
}
