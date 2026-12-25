use std::env;
use std::fmt::Write as _;
use std::fs;
use std::path::PathBuf;

use serde_json::Value;

fn grouped(value: u64) -> String {
    let digits = value.to_string();
    let mut text = String::new();
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            text.push('_');
        }
        text.push(digit);
    }
    text
}

fn main() {
    let source = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").expect("manifest dir"))
        .join("reference_release.json");
    println!("cargo:rerun-if-changed={}", source.display());
    let mut pins: Value =
        serde_json::from_slice(&fs::read(&source).expect("reference_release.json is readable"))
            .expect("reference_release.json is JSON");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        for field in ["size", "sha256"] {
            pins["engine"][field] = pins["linux_engine"][field].take();
        }
    }
    let text = |pointer: &str| {
        pins.pointer(pointer)
            .and_then(Value::as_str)
            .unwrap_or_else(|| panic!("{pointer} must be a string"))
            .to_owned()
    };
    let number = |pointer: &str| {
        pins.pointer(pointer)
            .and_then(Value::as_u64)
            .unwrap_or_else(|| panic!("{pointer} must be a number"))
    };
    let mut code = String::new();
    for (visibility, name, pointer) in [
        ("pub ", "ENGINE_LINE", "/engine/line"),
        ("pub ", "ENGINE_SHA256", "/engine/sha256"),
        ("pub ", "KIT_IDENTITY", "/kit/identity"),
        ("pub ", "PACK_SHA256", "/worker_pack/sha256"),
        ("pub ", "KIT_MANIFEST_SHA", "/kit/manifest/sha256"),
        ("", "VENDOR_DIGEST", "/vendor_digest"),
    ] {
        writeln!(
            code,
            "{visibility}const {name}: &str = {:?};",
            text(pointer)
        )
        .unwrap();
    }
    for (name, pointer) in [
        ("ENGINE_SIZE", "/engine/size"),
        ("PACK_SIZE", "/worker_pack/size"),
        ("KIT_MANIFEST_SIZE", "/kit/manifest/size"),
        ("KIT_FILE_COUNT", "/kit/files"),
        ("KIT_BYTES", "/kit/bytes"),
    ] {
        writeln!(
            code,
            "pub const {name}: u64 = {};",
            grouped(number(pointer))
        )
        .unwrap();
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("out dir")).join("reference.rs");
    fs::write(out, code).expect("reference.rs is written");
}
