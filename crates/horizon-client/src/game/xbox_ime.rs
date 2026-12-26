//! The Xbox system on-screen keyboard using CoreTextEditContext + InputPane via the C++/WinRT shell.
//! The C++ shell (App.cpp) owns the CoreTextEditContext and InputPane on the UI thread.
//! This module calls the C ABI `horizon_xbox_show_ime`, `horizon_xbox_ime_pending`,
//! `horizon_xbox_get_ime_result` which forward to the UI thread via CoreWindow::Dispatcher.

use std::ffi::CString;
use std::sync::{Mutex, Once};

#[link(name = "horizon_xbox")]
unsafe extern "C" {
    fn horizon_xbox_show_ime(show: bool, initial_text: *const i8, max_len: u32) -> bool;
    fn horizon_xbox_ime_pending() -> bool;
    fn horizon_xbox_get_ime_result(out: *mut i8, max_len: u32) -> u32;
}

/// (text the dialog opened with, text it closed with).
static RESULTS: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());
static PENDING_DEFAULT: Mutex<Option<String>> = Mutex::new(None);

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Probe is kept for API compatibility (the C++ shell initializes IME on startup).
pub(super) fn probe() {
    static LOGGED: Once = Once::new();
    LOGGED.call_once(|| {
        log::info!("xbox_ime: using CoreTextEditContext via C++ shell");
    });
}

/// Show the system text-entry dialog over the game. The system dialog cannot be
/// pre-filled, but `take()` still reports `default_text` as the "opened with" text so
/// the caller replaces the field's old content with the dialog's result.
/// Returns false if the IME is not available (caller falls back to its own OSK).
pub(super) fn show(default_text: &str, max_len: u32) -> bool {
    let clean: String = default_text.chars().filter(|&c| c != '\0').collect();
    let default_c = match CString::new(clean) {
        Ok(s) => s,
        Err(_) => CString::new("").unwrap(),
    };
    *lock(&PENDING_DEFAULT) = Some(default_text.to_string());
    let shown = unsafe {
        horizon_xbox_show_ime(true, default_c.as_ptr(), max_len)
    };
    if shown {
        log::info!("xbox_ime: system keyboard shown");
    } else {
        log::warn!("xbox_ime: system keyboard unavailable, caller should fall back to its OSK");
    }
    shown
}

/// The finished dialogs since the last call: (opened-with text, closed-with text).
pub(super) fn take() -> Vec<(String, String)> {
    let mut results = Vec::new();
    if !unsafe { horizon_xbox_ime_pending() } {
        return results;
    }
    let mut buf = vec![0i8; 256];
    let len = unsafe { horizon_xbox_get_ime_result(buf.as_mut_ptr(), buf.len() as u32) };
    if len == 0 {
        return results;
    }
    // The buffer is i8 on Windows; read it as raw bytes.
    let bytes = unsafe { std::slice::from_raw_parts(buf.as_ptr() as *const u8, len as usize) };
    let text = String::from_utf8_lossy(bytes).into_owned();
    let old = lock(&PENDING_DEFAULT).take().unwrap_or_default();
    results.push((old, text));
    std::mem::take(&mut *lock(&RESULTS)).into_iter().chain(results).collect()
}