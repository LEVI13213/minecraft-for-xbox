//! Horizon on Xbox Series S (UWP `x86_64-uwp-windows-msvc`):
//! Static library crate linked into the C++/WinRT `CoreWindow` UWP shell.
#![cfg(all(target_os = "windows", target_vendor = "uwp"))]
#![allow(unsafe_code)]

use std::ffi::{CStr, c_char, c_void};
use std::path::{Path, PathBuf};
use std::ptr::NonNull;

use horizon_client::game;
use horizon_client::game::xbox_input::{
    self, UWP_BACKGROUND, XboxGamepadReading,
};
use horizon_client::{crash, logging};
use winit::platform::uwp::{UwpEvent, push_event, set_core_window};

static MOD_API_LEVEL: [u8; 27] = horizon_mods::api_level::MARK;

fn cstr_to_path(ptr: *const c_char) -> Option<PathBuf> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: caller guarantees NUL-terminated UTF-8 path string for the duration of this call.
    let s = unsafe { CStr::from_ptr(ptr) }.to_str().ok()?;
    let trimmed = s.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(PathBuf::from(trimmed))
    }
}

/// Checks if a directory contains prepared Horizon resources (`horizon-resources.json`).
fn has_resources(dir: &Path) -> bool {
    dir.join("horizon-resources.json").is_file()
}

/// Resolves the resources directory on Xbox Series S:
/// 1. The package itself: the shell passes `Package::Current().InstalledLocation()\\resources`,
///    where the build embedded them (the normal case: one .msix, nothing to copy).
/// 2. `LocalState\\resources`, only as a developer override when the package carries none.
fn resolve_resources(explicit: Option<&Path>, home: &Path) -> PathBuf {
    if let Some(p) = explicit.filter(|p| has_resources(p)) {
        return p.to_path_buf();
    }
    let local_res = home.join("resources");
    if has_resources(&local_res) {
        return local_res;
    }
    log::error!(
        "no horizon-resources.json in the package ({:?}) nor in {}",
        explicit,
        local_res.display()
    );
    explicit.map(Path::to_path_buf).unwrap_or(local_res)
}

/// Copies the shader packs the package ships (`<install>\shaderpacks`, beside `resources`) into
/// `LocalState\shaderpacks`, once each: a name the player already has is left untouched, so their
/// own edits and downloads win. Horizon's own packs carry no Mojang data, so they ride in the
/// .msix; the game's `shaderpacks` scanner then lists them beside any the player installed.
/// Copies `dxcompiler.dll` and `dxil.dll` from the package install folder to `home` (LocalState)
/// so that `bundled_dll()` can find them via the current working directory fallback.
fn seed_dxc_dlls(home: &Path, bundled_resources: Option<&Path>) {
    let debug_path = home.join("dxc_dlls_debug.txt");
    let mut debug_content = String::new();
    
    let Some(install) = bundled_resources.and_then(Path::parent) else {
        debug_content.push_str("FAILED: bundled_resources parent not found\n");
        let _ = std::fs::write(&debug_path, debug_content);
        return;
    };
    debug_content.push_str(&format!("Package install folder: {}\n", install.display()));
    
    for dll in ["dxcompiler.dll", "dxil.dll"] {
        let src = install.join(dll);
        if !src.is_file() {
            debug_content.push_str(&format!("NOT FOUND: {} in install folder\n", dll));
            continue;
        }
        let dst = home.join(dll);
        if dst.exists() {
            debug_content.push_str(&format!("SKIP: {} already exists in LocalState\n", dll));
            continue;
        }
        match std::fs::copy(&src, &dst) {
            Ok(_) => {
                debug_content.push_str(&format!("COPIED: {} -> {}\n", dll, dst.display()));
            }
            Err(e) => {
                debug_content.push_str(&format!("ERROR copying {}: {}\n", dll, e));
            }
        }
    }
    let _ = std::fs::write(&debug_path, debug_content);
}

fn seed_shader_packs(home: &Path, bundled_resources: Option<&Path>) {
    // Debug: write to a file in LocalState since logging isn't initialized yet
    let debug_path = home.join("shaderpacks_debug.txt");
    let mut debug_content = String::new();
    
    // `bundled_resources` is `<install>\resources`; the packs sit beside it. Its parent is the
    // package's install folder (the `resources` component is dropped).
    let Some(from) = bundled_resources
        .and_then(Path::parent)
        .map(|install| install.join("shaderpacks"))
        .filter(|dir| dir.is_dir())
    else {
        debug_content.push_str("FAILED: bundled_resources parent or shaderpacks dir not found\n");
        if let Some(br) = bundled_resources {
            debug_content.push_str(&format!("bundled_resources: {}\n", br.display()));
            if let Some(parent) = br.parent() {
                debug_content.push_str(&format!("parent: {}\n", parent.display()));
                let sp = parent.join("shaderpacks");
                debug_content.push_str(&format!("shaderpacks path: {}\n", sp.display()));
                debug_content.push_str(&format!("shaderpacks exists: {}\n", sp.is_dir()));
            }
        }
        let _ = std::fs::write(&debug_path, debug_content);
        return;
    };
    debug_content.push_str(&format!("Found shaderpacks at: {}\n", from.display()));
    let to = home.join("shaderpacks");
    let Ok(entries) = std::fs::read_dir(&from) else {
        debug_content.push_str(&format!("FAILED: cannot read {}\n", from.display()));
        let _ = std::fs::write(&debug_path, debug_content);
        return;
    };
    debug_content.push_str(&format!("Reading entries from: {}\n", from.display()));
    for entry in entries.flatten() {
        let src = entry.path();
        let Some(name) = src.file_name() else {
            continue;
        };
        let dst = to.join(name);
        if dst.exists() {
            debug_content.push_str(&format!("SKIP: {} already exists in LocalState\n", name.to_string_lossy()));
            continue;
        }
        match copy_tree(&src, &dst) {
            Ok(()) => {
                debug_content.push_str(&format!("COPIED: {} -> {}\n", name.to_string_lossy(), dst.display()));
            }
            Err(e) => {
                debug_content.push_str(&format!("ERROR copying {}: {}\n", name.to_string_lossy(), e));
            }
        }
    }
    let _ = std::fs::write(&debug_path, debug_content);
}

/// Copies a file, or a folder and everything under it (the UWP `std` has no recursive copy).
fn copy_tree(from: &Path, to: &Path) -> std::io::Result<()> {
    if from.is_dir() {
        std::fs::create_dir_all(to)?;
        for entry in std::fs::read_dir(from)? {
            let entry = entry?;
            copy_tree(&entry.path(), &to.join(entry.file_name()))?;
        }
        Ok(())
    } else {
        if let Some(parent) = to.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::copy(from, to).map(|_| ())
    }
}

/// Writes a panic straight into `LocalState\panic.log`, past the buffered log.
///
/// The UWP std is built with `-Z build-std=std,panic_abort` (no unwinding tables on this tier-3
/// target), so a panic aborts and the process is gone the moment this hook returns. The game's
/// logger hands records to a writer thread, so anything it queued for the panic itself is lost;
/// this file is written and flushed here, before the abort.
fn install_direct_panic_log(home: &Path) {
    let path = home.join("panic.log");
    std::panic::set_hook(Box::new(move |info| {
        use std::io::Write as _;

        let location = info
            .location()
            .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
            .unwrap_or_else(|| "<unknown location>".to_string());
        let message = if let Some(text) = info.payload().downcast_ref::<&str>() {
            (*text).to_string()
        } else if let Some(text) = info.payload().downcast_ref::<String>() {
            text.clone()
        } else {
            "<non-string panic payload>".to_string()
        };
        let text = format!(
            "panic at {location}: {message}\nthread: {}\nbacktrace:\n{}\n",
            std::thread::current().name().unwrap_or("<unnamed>"),
            std::backtrace::Backtrace::force_capture()
        );
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
        {
            let _ = file.write_all(text.as_bytes());
            let _ = file.flush();
        }
    }));
}

/// Registers the active UWP `CoreWindow` (`IUnknown*` ABI pointer) before starting the game loop.
#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_init_window(
    core_window: *mut c_void,
    width: u32,
    height: u32,
    scale_factor: f64,
) {
    if let Some(ptr) = NonNull::new(core_window) {
        // SAFETY: `core_window` is kept alive by the C++/WinRT `CoreWindow` on the UI thread.
        unsafe { set_core_window(ptr, width, height, scale_factor) };
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_resize(width: u32, height: u32, scale_factor: f64) {
    push_event(UwpEvent::Resized {
        width,
        height,
        scale_factor,
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_focus(focused: bool) {
    push_event(UwpEvent::Focused(focused));
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_suspend() {
    UWP_BACKGROUND.store(true, std::sync::atomic::Ordering::Relaxed);
    // Motors off and the held buttons let go: the pad is read afresh on resume.
    xbox_input::reset();
    push_event(UwpEvent::Suspended);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_resume() {
    UWP_BACKGROUND.store(false, std::sync::atomic::Ordering::Relaxed);
    push_event(UwpEvent::Resumed);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_close() {
    push_event(UwpEvent::CloseRequested);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_key(virtual_key: u32, pressed: bool, repeat: bool) {
    push_event(UwpEvent::Key {
        virtual_key,
        pressed,
        repeat,
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_char(codepoint: u32) {
    if let Some(ch) = char::from_u32(codepoint) {
        push_event(UwpEvent::Character(ch));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_pointer_move(x: f64, y: f64) {
    push_event(UwpEvent::PointerMoved { x, y });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_pointer_button(button: u8, pressed: bool) {
    push_event(UwpEvent::PointerButton { button, pressed });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_pointer_wheel(delta_x: f32, delta_y: f32) {
    push_event(UwpEvent::PointerWheel { delta_x, delta_y });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_update_gamepad(reading: XboxGamepadReading) {
    xbox_input::update_reading(reading);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_register_rumble_cb(cb: extern "C" fn(f32, f32, f32, f32)) {
    xbox_input::register_rumble_callback(cb);
}

/// Entry point invoked on the Rust game thread by the C++/WinRT UWP shell.
#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_main(
    home_utf8: *const c_char,
    bundled_resources_utf8: *const c_char,
) {
    std::hint::black_box(&MOD_API_LEVEL);

    let home = cstr_to_path(home_utf8).unwrap_or_else(|| PathBuf::from("."));
    let _ = std::fs::create_dir_all(&home);
    let explicit_res = cstr_to_path(bundled_resources_utf8);
    let resources = resolve_resources(explicit_res.as_deref(), &home);

    // SAFETY: called once on the game thread before spawning Horizon workers.
    unsafe {
        std::env::set_var("HORIZON_HOME", &home);
        std::env::set_var("HORIZON_RESOURCES", &resources);
        std::env::set_var("HOME", &home);
        std::env::set_var("HORIZON_GRAPHICS_API", "dx12");
        std::env::set_var("HORIZON_CACHE", home.join("horizon-cache"));
        std::env::set_var("TMPDIR", home.join("tmp"));
        // The workers and the game's own threads start with Rust's 2 MB default otherwise, and the
        // console's graphics driver overruns a small stack (see the vcxproj's /STACK).
        std::env::set_var("RUST_MIN_STACK", (64 * 1024 * 1024).to_string());
    }

    let _ = std::env::set_current_dir(&home);
    for dir in ["saves", "resourcepacks", "mods", "shaderpacks", "tmp"] {
        let _ = std::fs::create_dir_all(home.join(dir));
    }
    // Copy DXC DLLs from package install folder to LocalState so bundled_dll() can find them
    // via the current working directory fallback (UWP current_exe() may not locate them reliably).
    seed_dxc_dlls(&home, explicit_res.as_deref());
    // The shader packs the .msix ships (Horizon's own) become the player's, once: a pack already
    // in LocalState\shaderpacks is left as it is, so their own edits and downloads win. They then
    // list in Options > Horizon Settings > Shader Packs like any other.
    seed_shader_packs(&home, explicit_res.as_deref());

    logging::init(&home, "Render thread");
    log::info!(
        "Horizon {} (Xbox Series S UWP) home={} resources={}",
        crash::version(),
        home.display(),
        resources.display()
    );

    // Switches the Device Portal can make. It can create and delete folders in `LocalState` but not
    // write files, so each switch is a folder: `startup-trace` writes the start's timeline
    // (`tools/startup_trace.py` reads it, Perfetto opens it), `spikes` logs every frame slower than
    // 20 ms. Each costs one check here and nothing after.
    let trace = home.join("startup-trace").is_dir();
    let spikes = home.join("spikes").is_dir();
    if trace || spikes {
        // SAFETY: the game's threads start below, in `game::run_with`.
        unsafe {
            if trace {
                std::env::set_var("HORIZON_STARTUP_TRACE", home.join("startup-trace.json"));
            }
            if spikes {
                std::env::set_var("HORIZON_SPIKES", "20");
            }
        }
        if trace {
            log::info!("Horizon: startup trace on (startup-trace.json)");
        }
        if spikes {
            log::info!("Horizon: spikes on (frames slower than 20 ms)");
        }
    }

    install_direct_panic_log(&home);
    crash::install(home.clone(), "client");
    // The start's timeline, when the `startup-trace` switch above asked for it: the desktop entry
    // point does this too (`entry.rs`), and the Xbox one has its own way in.
    horizon_client::spans::startup::init(std::time::Instant::now());

    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(game::run_with)) {
        Ok(Ok(())) => log::info!("Horizon Xbox exited cleanly"),
        Ok(Err(error)) => {
            log::error!("Horizon Xbox error: {error}");
            crash::report_error(&home, "client", &*error);
        }
        Err(_) => log::error!("Horizon Xbox: game thread panicked"),
    }
    logging::flush();
}
