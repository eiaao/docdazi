use serde_json::Value;

/// The command line has no Tauri to ask: it finds the app's data by the same identifier, also when a
/// build was given another one (`tauri build --config`).
fn identifier() -> String {
    let read = |text: &str| serde_json::from_str::<Value>(text).expect("the configuration is JSON")["identifier"].as_str().map(str::to_string);
    let given = std::env::var("TAURI_CONFIG").ok().and_then(|text| read(&text));
    given.or_else(|| read(&std::fs::read_to_string("tauri.conf.json").expect("tauri.conf.json"))).expect("an identifier")
}

fn main() {
    println!("cargo:rustc-env=DOCDAZI_IDENTIFIER={}", identifier());
    #[cfg(feature = "app")]
    tauri_build::build()
}
