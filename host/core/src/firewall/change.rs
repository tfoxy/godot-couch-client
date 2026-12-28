//! A fake rule store with the choice of `rules.ps1` written again, for the tests: no test here
//! runs PowerShell. `examples/firewall-check.rs self-test` holds the script to the same fixtures.

use super::{same_path, Facts, Rule, Target};

/// A rule under one of this installation's names.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct Own {
    pub name: String,
    pub program: String,
    pub allow: bool,
    pub profiles: u8,
}

#[derive(Debug, PartialEq)]
pub(super) struct Plan {
    pub disable: Vec<String>,
    /// The profiles of the two rules; 0 makes none.
    pub profiles: u8,
}

pub(super) fn names(id: &str) -> [(String, &'static str); 2] {
    ["TCP", "UDP"].map(|protocol| (format!("CouchHost-Inbound-{protocol}-{id}"), protocol))
}

/// `None` changes nothing.
pub(super) fn plan(facts: &Facts, own: &[Own], target: &Target, id: &str) -> Option<Plan> {
    let names = names(id).map(|(name, _)| name);
    let own = || own.iter().filter(|own| names.contains(&own.name));
    if own().any(|own| !same_path(&own.program, &target.path) || !own.allow) || facts.active == 0 {
        return None;
    }
    let on = facts.active & facts.on;
    if on == 0 {
        return Some(Plan {
            disable: Vec::new(),
            profiles: 0,
        });
    }
    Some(Plan {
        disable: facts
            .rules
            .iter()
            .filter(|rule| {
                rule.block
                    && rule.local
                    && !names.contains(&rule.name)
                    && rule.profiles & on != 0
                    && rule.counts(target)
            })
            .map(|rule| rule.name.clone())
            .collect(),
        profiles: own().fold(on, |bits, own| bits | own.profiles),
    })
}

/// What `apply.ps1` does with a plan.
pub(super) fn apply(facts: &mut Facts, own: &mut Vec<Own>, plan: &Plan, target: &Target, id: &str) {
    for rule in &mut facts.rules {
        if plan.disable.contains(&rule.name) {
            rule.enabled = false;
        }
    }
    if plan.profiles == 0 {
        return;
    }
    for (name, protocol) in names(id) {
        facts.rules.retain(|rule| rule.name != name);
        own.retain(|own| own.name != name);
        own.push(Own {
            name: name.clone(),
            program: target.path.clone(),
            allow: true,
            profiles: plan.profiles,
        });
        facts.rules.push(Rule {
            name,
            display_name: String::new(),
            program: target.path.clone(),
            inbound: true,
            enabled: true,
            block: false,
            allow: true,
            profiles: plan.profiles,
            local: true,
            protocol: protocol.into(),
            ports: vec!["Any".into()],
            remote: vec!["LocalSubnet".into()],
            limited: false,
        });
    }
}
