//! The PowerShell scripts: constants, into which the game's path, port, name and the players'
//! interface index go as data.
//!
//! A text goes in as Base64 of its UTF-16 inside one single-quoted literal, which no text can
//! end, and the port and interface index as numbers. A script goes to `powershell.exe` as the
//! text of `-Command`, inside one pair of double quotes and so without any of its own: the
//! command line of an elevated process is limited, and `-EncodedCommand` takes 8 characters for
//! every 3.

use std::num::NonZeroU32;

use super::Target;

const HEADER: &str = include_str!("header.ps1");
const GATHER: &str = include_str!("gather.ps1");
const RULES: &str = include_str!("rules.ps1");
const REPORT: &str = include_str!("report.ps1");
const APPLY: &str = include_str!("apply.ps1");

/// What every script starts with: the system's modules and programs only, and the game as
/// `$path`, `$port`, `$title` and the players' network as `$index`.
pub fn header(target: &Target, index: NonZeroU32) -> String {
    compact(HEADER)
        .replace("@PATH@", &wide_base64(&target.path))
        .replace("@PORT@", &target.port.to_string())
        .replace("@INDEX@", &index.to_string())
        .replace("@TITLE@", &wide_base64(&target.title))
}

/// The change's choice of rules, which changes nothing by itself.
pub fn rules() -> String {
    compact(RULES)
}

/// `Write-Report`, which the elevated change has no use for.
pub fn report() -> String {
    compact(REPORT)
}

/// Reports the facts of the firewall and changes nothing.
pub fn query(target: &Target, index: NonZeroU32) -> String {
    let asked = "Write-Report (Get-Facts)";
    // In the elevated script this line stays a comment, removed by compact.
    let gather = GATHER.replace("# Query only: ", "");
    [
        header(target, index),
        report(),
        compact(&gather),
        asked.into(),
    ]
    .join("\n")
}

/// The change, which is run elevated.
pub fn fix(target: &Target, index: NonZeroU32) -> String {
    [
        header(target, index),
        compact(GATHER),
        rules(),
        compact(APPLY),
    ]
    .join("\n")
}

/// A script without its comments, indentation and empty lines, which would only take room on the
/// command line.
fn compact(script: &str) -> String {
    let lines = script.lines().map(str::trim);
    lines
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .collect::<Vec<_>>()
        .join("\n")
}

/// The command line of `powershell.exe` that runs `script`, which has no double quote.
pub fn command_line(script: &str) -> String {
    format!("-NoProfile -NonInteractive -Command \"{script}\"")
}

/// A text as Base64 of its UTF-16: a path on the way into a script, or a script as
/// `powershell.exe -EncodedCommand` takes it.
pub fn encoded(text: &str) -> String {
    wide_base64(text)
}

fn wide_base64(text: &str) -> String {
    let bytes: Vec<u8> = text.encode_utf16().flat_map(u16::to_le_bytes).collect();
    base64(&bytes)
}

const DIGITS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub(super) fn base64(bytes: &[u8]) -> String {
    let mut text = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let group = (0..3).fold(0u32, |group, at| {
            group << 8 | u32::from(chunk.get(at).copied().unwrap_or(0))
        });
        for at in 0..4 {
            if at <= chunk.len() {
                text.push(char::from(DIGITS[(group >> (18 - 6 * at)) as usize & 63]));
            } else {
                text.push('=');
            }
        }
    }
    text
}

/// The bytes of a Base64 text, or `None` when it is not one.
pub fn decode(text: &str) -> Option<Vec<u8>> {
    let digits = text.trim().trim_end_matches('=');
    let mut bytes = Vec::with_capacity(digits.len() * 3 / 4);
    let (mut group, mut bits) = (0u32, 0);
    for digit in digits.bytes() {
        let value = DIGITS.iter().position(|&known| known == digit)?;
        group = (group << 6 | value as u32) & 0xffff;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            bytes.push((group >> bits) as u8);
        }
    }
    Some(bytes)
}
