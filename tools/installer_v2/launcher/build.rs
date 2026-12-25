fn main() {
    let pins = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../installer/reference_release.json");
    println!("cargo:rerun-if-changed={}", pins.display());
    let pins: serde_json::Value =
        serde_json::from_slice(&std::fs::read(&pins).expect("reference pins")).expect("JSON");
    let version = pins["engine"]["version"].as_str().expect("engine version");
    println!("cargo:rustc-env=SG_NATIVE_VERSION={version}");
    // LOAD_LIBRARY_SEARCH_SYSTEM32: ignore DLLs placed beside a downloaded Setup.
    println!("cargo:rustc-link-arg-bin=sg-launch=/DEPENDENTLOADFLAG:0x800");
    println!("cargo:rerun-if-env-changed=SG_RESOURCE");
    if let Some(path) = std::env::var_os("SG_RESOURCE") {
        let path = std::path::Path::new(&path)
            .canonicalize()
            .expect("resource");
        println!("cargo:rerun-if-changed={}", path.display());
        println!("cargo:rustc-link-arg-bin=sg-launch={}", path.display());
    }
}
