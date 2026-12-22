//! The icon, and the version shown in Explorer. The manifest (DPI, controls) comes with GPUI.

fn main() {
    println!("cargo:rerun-if-changed=assets/icon.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let mut resource = winresource::WindowsResource::new();
    resource
        .set_icon("assets/icon.ico")
        .set_language(0x0804)
        .set("ProductName", "私音")
        .set("FileDescription", "私音")
        .set("InternalName", "PrivSong")
        .set("OriginalFilename", "PrivSong.exe");
    resource.compile().expect("rc.exe comes with the Windows SDK");
}
