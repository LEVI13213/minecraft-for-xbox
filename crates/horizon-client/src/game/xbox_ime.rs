//! The Xbox system on-screen keyboard: `XGameUiShowTextEntryAsync` from `xgameruntime.dll`,
//! loaded at runtime with `LoadPackagedLibrary` (a system DLL on the console; no GDK import
//! lib needed, and UWP code integrity is happy because it is a signed OS component). The
//! system dialog edits `default_text` and returns the whole new string when it closes; the
//! result is queued here and drained by the game loop (`take`), applied like the OSK's output.

use std::ffi::{c_char, c_void, CString};
use std::ptr;
use std::sync::Mutex;

/// `XAsyncBlock` as xgameruntime expects it (xasync.h: queue, context, callback, internal[4]).
#[repr(C)]
struct XAsyncBlock {
    queue: *mut c_void,
    context: *mut c_void,
    callback: Option<unsafe extern "system" fn(*mut XAsyncBlock)>,
    internal: [*mut c_void; 4],
}

type ShowTextEntryAsync = unsafe extern "system" fn(
    *mut XAsyncBlock,
    *const c_char,
    *const c_char,
    *const c_char,
    u32,
    u32,
) -> i32;
type TextEntryResultSize = unsafe extern "system" fn(*mut XAsyncBlock, *mut u32) -> i32;
type TextEntryResult =
    unsafe extern "system" fn(*mut XAsyncBlock, u32, *mut c_char, *mut u32) -> i32;
type AsyncGetStatus = unsafe extern "system" fn(*mut XAsyncBlock, i32) -> i32;
type AsyncClose = unsafe extern "system" fn(*mut XAsyncBlock);

#[derive(Clone, Copy)]
struct Xgr {
    show: ShowTextEntryAsync,
    result_size: TextEntryResultSize,
    result: TextEntryResult,
    get_status: AsyncGetStatus,
    close: AsyncClose,
}

#[link(name = "windowsapp")]
unsafe extern "system" {
    fn LoadPackagedLibrary(lpwlibfilename: *const u16, reserved: u32) -> isize;
    fn GetProcAddress(hmodule: isize, lpprocname: *const u8) -> *mut c_void;
}
#[link(name = "kernel32")]
unsafe extern "system" {
    fn LoadLibraryExW(lpfilename: *const u16, hfile: isize, dwflags: u32) -> isize;
    fn GetModuleHandleW(lpmodulename: *const u16) -> isize;
}
const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x0000_0800;
#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetLastError() -> u32;
}

/// `None` = not tried yet, `Some(None)` = load failed, `Some(Some(..))` = the functions.
static XGR: Mutex<Option<Option<Xgr>>> = Mutex::new(None);
/// (text the dialog opened with, text it closed with).
static RESULTS: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());
static PENDING_DEFAULT: Mutex<Option<String>> = Mutex::new(None);

const S_OK: i32 = 0;
const ERROR_CANCELLED: i32 = 0x8007_04C7u32 as i32;

fn utf16(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn load() -> Option<Xgr> {
    let mut guard = lock(&XGR);
    if let Some(cached) = *guard {
        return cached;
    }
    // SAFETY: the name is a valid null-terminated UTF-16 string; the handle is only used here.
    // xgameruntime.dll is an OS component (System32), not part of the package, so the packaged
    // load fails with 0x7e; LOAD_LIBRARY_SEARCH_SYSTEM32 is the CI-allowed way to get it.
    let name = utf16("xgameruntime.dll");
    let full = utf16("C:\\Windows\\System32\\xgameruntime.dll");
    // The GDK runtime may already be mapped into the process: try that first, then the
    // package, then System32 by bare name (CI-allowed), then by absolute path.
    let mut handle = unsafe { GetModuleHandleW(name.as_ptr()) };
    if handle == 0 {
        handle = unsafe { LoadPackagedLibrary(name.as_ptr(), 0) };
    }
    if handle == 0 {
        handle = unsafe { LoadLibraryExW(name.as_ptr(), 0, LOAD_LIBRARY_SEARCH_SYSTEM32) };
    }
    if handle == 0 {
        const LOAD_WITH_ALTERED_SEARCH_PATH: u32 = 0x0000_0008;
        handle = unsafe { LoadLibraryExW(full.as_ptr(), 0, LOAD_WITH_ALTERED_SEARCH_PATH) };
    }
    if handle == 0 {
        let err = unsafe { GetLastError() };
        log::warn!("xbox_ime: loading xgameruntime.dll failed, GetLastError={err:#x}");
        *guard = Some(None);
        return None;
    }
    unsafe {
        let get = |n: &str| -> *mut c_void {
            let c = CString::new(n).expect("static name");
            GetProcAddress(handle, c.as_ptr().cast())
        };
        let x = Xgr {
            show: std::mem::transmute_copy(&get("XGameUiShowTextEntryAsync")),
            result_size: std::mem::transmute_copy(&get("XGameUiShowTextEntryResultSize")),
            result: std::mem::transmute_copy(&get("XGameUiShowTextEntryResult")),
            get_status: std::mem::transmute_copy(&get("XAsyncGetStatus")),
            close: std::mem::transmute_copy(&get("XAsyncClose")),
        };
        let missing = [
            ("XGameUiShowTextEntryAsync", x.show as usize == 0),
        ];
        if x.show as usize == 0
            || x.result_size as usize == 0
            || x.result as usize == 0
            || x.get_status as usize == 0
            || x.close as usize == 0
        {
            log::warn!("xbox_ime: xgameruntime.dll misses XGameUi/XAsync exports: {missing:?}");
            *guard = Some(None);
            return None;
        }
        log::info!("xbox_ime: xgameruntime.dll loaded, XGameUiShowTextEntryAsync ready");
        *guard = Some(Some(x));
        Some(x)
    }
}

/// Load xgameruntime.dll and log readiness without opening the dialog; called once at startup
/// so the gamelog shows whether the native system keyboard is available.
pub(super) fn probe() {
    let _ = load();
}

/// Show the system text-entry dialog over the game, pre-filled with `default_text`. Returns
/// false when the runtime is unavailable (the caller then falls back to Horizon's own OSK).
pub(super) fn show(default_text: &str, max_len: u32) -> bool {
    let Some(x) = load() else { return false };
    *lock(&PENDING_DEFAULT) = Some(default_text.to_string());
    let block = Box::new(XAsyncBlock {
        queue: ptr::null_mut(),
        context: ptr::null_mut(),
        callback: Some(on_complete),
        internal: [ptr::null_mut(); 4],
    });
    let raw = Box::into_raw(block);
    // Interior NULs would truncate the C string: strip them.
    let clean: String = default_text.chars().filter(|&c| c != '\0').collect();
    let default = CString::new(clean).unwrap_or_else(|_| CString::new("").unwrap());
    let title = CString::new("Horizon").unwrap();
    // SAFETY: `raw` is a valid, fully initialized XAsyncBlock; the optional title/description
    // pointers are null (allowed), `default` is a valid C string.
    let hr = unsafe {
        (x.show)(
            raw,
            title.as_ptr(),
            ptr::null(),
            default.as_ptr(),
            0, // XGameUiTextEntryInputScope::Default
            max_len,
        )
    };
    if hr < 0 {
        log::warn!("xbox_ime: XGameUiShowTextEntryAsync failed: {hr:#x}");
        // The callback will not fire: reclaim the block ourselves.
        drop(unsafe { Box::from_raw(raw) });
        *lock(&PENDING_DEFAULT) = None;
        return false;
    }
    true
}

/// The dialogs' completion: read the result text, queue it, close the async block.
unsafe extern "system" fn on_complete(block: *mut XAsyncBlock) {
    let Some(x) = load() else { return };
    // SAFETY: the block is alive until XAsyncClose; it is ours (made in `show`).
    let status = unsafe { (x.get_status)(block, 0) };
    if status == S_OK {
        let mut size = 0u32;
        if unsafe { (x.result_size)(block, &mut size) } == S_OK && size > 0 {
            let mut buf = vec![0u8; size as usize];
            let mut used = 0u32;
            if unsafe { (x.result)(block, size, buf.as_mut_ptr().cast(), &mut used) } == S_OK {
                let mut n = (used as usize).min(size as usize);
                if n > 0 && buf[n - 1] == 0 {
                    n -= 1;
                }
                let text = String::from_utf8_lossy(&buf[..n]).into_owned();
                let old = lock(&PENDING_DEFAULT).take().unwrap_or_default();
                lock(&RESULTS).push((old, text));
            }
        }
    } else if status != ERROR_CANCELLED {
        log::warn!("xbox_ime: text entry ended with status {status:#x}");
    }
    unsafe {
        (x.close)(block);
        drop(Box::from_raw(block));
    }
}

/// The finished dialogs since the last call: (opened-with text, closed-with text).
pub(super) fn take() -> Vec<(String, String)> {
    std::mem::take(&mut *lock(&RESULTS))
}
