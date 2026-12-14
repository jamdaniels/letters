//! Windows: embeds the app icon into the executable, so Explorer, the taskbar and the window
//! (through `rune::set_app_icon_resource(1)`) all show it.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    #[cfg(windows)]
    {
        println!("cargo:rerun-if-changed=resources/AppIcon.ico");
        winresource::WindowsResource::new()
            .set_icon("resources/AppIcon.ico")
            .compile()
            .expect("embed Windows resources");
    }
}
