fn main() {
    println!("cargo:rerun-if-changed=csrc/ma_bridge.c");
    println!("cargo:rerun-if-changed=csrc/miniaudio.h");

    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();

    let mut build = cc::Build::new();
    build.file("csrc/ma_bridge.c").include("csrc").warnings(false);

    match target_os.as_str() {
        "macos" => {
            build.define("MA_NO_RUNTIME_LINKING", None);
            println!("cargo:rustc-link-lib=framework=CoreFoundation");
            println!("cargo:rustc-link-lib=framework=CoreAudio");
            println!("cargo:rustc-link-lib=framework=AudioToolbox");
        }
        "linux" => {
            // miniaudio dynamically loads PulseAudio / PipeWire / ALSA via dlopen at runtime!
            // Zero libasound / libpulse link-time dependencies for effortless ARM64 & x64 cross-builds.
            println!("cargo:rustc-link-lib=dl");
            println!("cargo:rustc-link-lib=pthread");
            println!("cargo:rustc-link-lib=m");
        }
        "windows" => {
            println!("cargo:rustc-link-lib=ole32");
            println!("cargo:rustc-link-lib=user32");
        }
        _ => {}
    }

    build.compile("convx_miniaudio");
}
