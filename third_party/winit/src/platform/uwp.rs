//! # Windows UWP / Xbox Series S (`CoreWindow`)
//!
//! Bridges the UWP `IFrameworkView` / `CoreWindow` lifecycle and events into `winit`.
#![cfg(uwp_platform)]

use std::collections::VecDeque;
use std::ffi::c_void;
use std::ptr::NonNull;
use std::sync::{Condvar, Mutex, OnceLock};

/// Events forwarded from the UWP `CoreWindow` C++/WinRT shell into the `winit` event loop.
#[derive(Debug, Clone)]
pub enum UwpEvent {
    Resized { width: u32, height: u32, scale_factor: f64 },
    Focused(bool),
    Suspended,
    Resumed,
    CloseRequested,
    RedrawRequested,
    Key { virtual_key: u32, pressed: bool, repeat: bool },
    Character(char),
    PointerMoved { x: f64, y: f64 },
    PointerButton { button: u8, pressed: bool },
    PointerWheel { delta_x: f32, delta_y: f32 },
}

#[derive(Debug)]
pub(crate) struct CoreWindowState {
    pub(crate) ptr: usize,
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) scale_factor: f64,
}

static CORE_WINDOW: OnceLock<Mutex<CoreWindowState>> = OnceLock::new();
static EVENT_QUEUE: OnceLock<(Mutex<VecDeque<UwpEvent>>, Condvar)> = OnceLock::new();

pub(crate) fn core_window_lock() -> &'static Mutex<CoreWindowState> {
    CORE_WINDOW.get_or_init(|| {
        Mutex::new(CoreWindowState {
            ptr: 0,
            width: 1920,
            height: 1080,
            scale_factor: 1.0,
        })
    })
}

pub(crate) fn event_queue() -> &'static (Mutex<VecDeque<UwpEvent>>, Condvar) {
    EVENT_QUEUE.get_or_init(|| (Mutex::new(VecDeque::new()), Condvar::new()))
}

/// Registers the active UWP `CoreWindow` ABI pointer (`IUnknown*`) and initial physical size.
///
/// # Safety
/// `core_window` must remain valid for the lifetime of the UWP `CoreWindow`.
pub unsafe fn set_core_window(
    core_window: NonNull<c_void>,
    width: u32,
    height: u32,
    scale_factor: f64,
) {
    let mut state = core_window_lock().lock().unwrap_or_else(|e| e.into_inner());
    state.ptr = core_window.as_ptr() as usize;
    state.width = width.max(1);
    state.height = height.max(1);
    state.scale_factor = if scale_factor > 0.0 { scale_factor } else { 1.0 };
}

/// Pushes an event from the C++/WinRT UI thread into the `winit` event loop.
pub fn push_event(event: UwpEvent) {
    if let UwpEvent::Resized { width, height, scale_factor } = &event {
        let mut state = core_window_lock().lock().unwrap_or_else(|e| e.into_inner());
        state.width = (*width).max(1);
        state.height = (*height).max(1);
        if *scale_factor > 0.0 {
            state.scale_factor = *scale_factor;
        }
    }
    let (lock, cvar) = event_queue();
    let mut queue = lock.lock().unwrap_or_else(|e| e.into_inner());
    queue.push_back(event);
    cvar.notify_all();
}
