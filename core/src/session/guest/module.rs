use wasmparser::{
    DataKind, ExternalKind, Operator, Parser, Payload, ValType, Validator, WasmFeatures,
};

pub const MODULE_LIMIT: usize = 512 * 1024;

/// Validate the exact bytes the runner will instantiate. A fixed maximum
/// alone doesn't exclude memory.grow (including growth by zero).
pub fn preflight(bytes: &[u8]) -> bool {
    bytes.len() <= MODULE_LIMIT && module(bytes).is_some()
}

fn module(bytes: &[u8]) -> Option<()> {
    let features = WasmFeatures::WASM1
        | WasmFeatures::SIGN_EXTENSION
        | WasmFeatures::SATURATING_FLOAT_TO_INT
        | WasmFeatures::BULK_MEMORY;
    Validator::new_with_features(features)
        .validate_all(bytes)
        .ok()?;

    let mut signatures = Vec::new();
    let mut functions = Vec::new();
    let mut memory = None;
    let mut exported = false;
    let mut step = false;
    for part in Parser::new(0).parse_all(bytes) {
        match part.ok()? {
            Payload::TypeSection(section) => {
                for ty in section.into_iter_err_on_gc_types() {
                    let ty = ty.ok()?;
                    signatures
                        .push(ty.params() == [ValType::I32] && ty.results() == [ValType::I32]);
                }
            }
            Payload::FunctionSection(section) => {
                for index in section {
                    functions.push(*signatures.get(index.ok()? as usize)?);
                }
            }
            Payload::MemorySection(section) => {
                (section.count() == 1).then_some(())?;
                let ty = section.into_iter().next()?.ok()?;
                if ty.memory64
                    || ty.shared
                    || ty.page_size_log2.is_some()
                    || !(1..=64).contains(&ty.initial)
                    || ty.maximum != Some(ty.initial)
                {
                    return None;
                }
                memory = Some(ty.initial as usize * 65536);
            }
            Payload::ExportSection(section) => {
                for item in section {
                    let item = item.ok()?;
                    match (item.name, item.kind, item.index) {
                        ("memory", ExternalKind::Memory, 0) => exported = true,
                        ("step", ExternalKind::Func, index) => {
                            step = *functions.get(index as usize)?
                        }
                        _ => return None,
                    }
                }
            }
            Payload::CodeSectionEntry(body) => {
                for op in body.get_operators_reader().ok()? {
                    if matches!(op.ok()?, Operator::MemoryGrow { .. }) {
                        return None;
                    }
                }
            }
            Payload::DataSection(section) => {
                for segment in section {
                    let segment = segment.ok()?;
                    if let DataKind::Active { offset_expr, .. } = segment.kind {
                        // In this feature set a valid active offset can only be
                        // an i32 constant because imports are forbidden.
                        let Operator::I32Const { value } =
                            offset_expr.get_operators_reader().read().ok()?
                        else {
                            return None;
                        };
                        let start = usize::try_from(value).ok()?;
                        if start < super::RESERVED
                            || start.checked_add(segment.data.len())? > memory?
                        {
                            return None;
                        }
                    }
                }
            }
            Payload::Version { .. }
            | Payload::End(_)
            | Payload::GlobalSection(_)
            | Payload::CodeSectionStart { .. }
            | Payload::CustomSection(_)
            | Payload::DataCountSection { .. } => {}
            Payload::ImportSection(s) if s.count() == 0 => {}
            Payload::TableSection(s) if s.count() == 0 => {}
            Payload::ElementSection(s) if s.count() == 0 => {}
            _ => return None,
        }
    }
    (step && exported && memory.is_some()).then_some(())
}
