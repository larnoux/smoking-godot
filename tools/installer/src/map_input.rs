pub mod bundle_key;
pub mod derive_reader;
pub mod inputs;
pub mod kit_identity;
pub mod staging;
pub mod units;
pub mod vis_sidecar;

use serde::Serialize;

fn is_sha256(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}

fn compact_ascii(value: &impl Serialize) -> Result<String, serde_json::Error> {
    let style = crate::python_json::Style {
        sorted: false,
        compact: true,
        ..crate::python_json::GRAPH
    };
    crate::python_json::dumps(&serde_json::to_value(value)?, style)
        .map_err(|error| serde_json::Error::io(std::io::Error::other(error)))
}
