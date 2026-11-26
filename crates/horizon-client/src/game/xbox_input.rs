//! Xbox Series S / UWP hardware controller bridge (`Windows.Gaming.Input`).
//!
//! The C++/WinRT UWP shell polls `winrt::Windows::Gaming::Input::Gamepad` and delivers
//! one [`XboxGamepadReading`] per poll through `horizon_xbox_update_gamepad`. This module
//! keeps the latest reading and turns it into a [`PadState`] that `pad.rs` reads as its
//! hardware pad (the same way `android_input.rs` does on Android), so the controller plays
//! like one on the desktop: bindings, menu cursor, deadzones and glyphs.
//!
//! Rumble goes the other way: the game asks for a [`Rumble`], this module plays its
//! steps one after the other and drives `Gamepad::Vibration` through the callback the
//! shell registered with `horizon_xbox_register_rumble_cb`.
use horizon_client::gamepad::{Button, GlyphStyle, PadState, Pulse};
use std::collections::VecDeque;
use std::sync::atomic::AtomicBool;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

/// Packed controller state passed from C++/WinRT `Windows.Gaming.Input::Gamepad`.
///
/// `buttons` uses Horizon's own bit order (`1 << Button as u32`):
/// A=0 B=1 X=2 Y=3, left shoulder=4, right shoulder=5, (triggers 6 and 7 stay clear: the
/// analog values are used), View=8, Menu=9, left stick click=10, right stick click=11,
/// D-pad up=12 down=13 left=14 right=15.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct XboxGamepadReading {
    pub connected: u8,
    pub _pad: [u8; 3],
    pub buttons: u32,
    pub left_x: f32,
    pub left_y: f32,
    pub right_x: f32,
    pub right_y: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
}

/// The rumble callback: left (low-frequency) motor, right (high-frequency) motor, left
/// trigger motor, right trigger motor, each 0..1.
pub type RumbleCallback = extern "C" fn(f32, f32, f32, f32);

#[derive(Default)]
struct Shared {
    reading: XboxGamepadReading,
    /// Pad connections since the last `take_connected` (a pad was plugged in or woke up).
    connected_events: u32,
    /// Pad disconnections since the last `take_disconnected`.
    disconnected_events: u32,
    rumble_cb: Option<RumbleCallback>,
    /// The steps of the rumble playing: strength and the moment each one ends, in order.
    steps: VecDeque<(Pulse, Duration)>,
    step_until: Option<Instant>,
}

static SHARED: OnceLock<Mutex<Shared>> = OnceLock::new();

/// The app is suspended or in the background (the shell's lifecycle events set it).
pub static UWP_BACKGROUND: AtomicBool = AtomicBool::new(false);

fn shared() -> std::sync::MutexGuard<'static, Shared> {
    SHARED
        .get_or_init(|| Mutex::new(Shared::default()))
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Calls the shell's rumble callback; never while holding the lock, so the shell can
/// call back into this module from the same thread.
fn drive(cb: Option<RumbleCallback>, strong: f32, weak: f32) {
    if let Some(cb) = cb {
        let strong = strong.clamp(0.0, 1.0);
        let weak = weak.clamp(0.0, 1.0);
        // The impulse triggers follow the main motors, more gently.
        cb(strong, weak, strong * 0.25, weak * 0.25);
    }
}

/// Updates the active controller reading from `Windows.Gaming.Input::Gamepad`.
/// Called by the shell's polling thread.
pub fn update_reading(reading: XboxGamepadReading) {
    let mut s = shared();
    let was = s.reading.connected != 0;
    let now = reading.connected != 0;
    if !was && now {
        s.connected_events += 1;
    } else if was && !now {
        s.disconnected_events += 1;
        s.steps.clear();
        s.step_until = None;
    }
    s.reading = reading;
}

/// Registers the C++/WinRT callback used to drive `Gamepad::Vibration`.
pub fn register_rumble_callback(cb: RumbleCallback) {
    shared().rumble_cb = Some(cb);
}

/// Clears held controller inputs and stops the motors (the app is suspended).
pub fn reset() {
    let cb = {
        let mut s = shared();
        let connected = s.reading.connected;
        s.reading = XboxGamepadReading {
            connected,
            ..XboxGamepadReading::default()
        };
        s.steps.clear();
        s.step_until = None;
        s.rumble_cb
    };
    drive(cb, 0.0, 0.0);
}

/// The controller as the game reads it, in Horizon's `PadState` layout.
pub(super) fn pad_state() -> PadState {
    let r = shared().reading;
    if r.connected == 0 {
        return PadState::default();
    }
    // Windows.Gaming.Input has +1 up on the sticks, as `PadState` does. The triggers are
    // analog: `Edges` turns them into LT/RT presses past the player's threshold.
    PadState {
        buttons: r.buttons & !(Button::LeftTrigger.bit() | Button::RightTrigger.bit()),
        left: [r.left_x.clamp(-1.0, 1.0), r.left_y.clamp(-1.0, 1.0)],
        right: [r.right_x.clamp(-1.0, 1.0), r.right_y.clamp(-1.0, 1.0)],
        triggers: [
            r.left_trigger.clamp(0.0, 1.0),
            r.right_trigger.clamp(0.0, 1.0),
        ],
    }
}

/// A controller connected since the last call.
pub(super) fn take_connected() -> u32 {
    std::mem::take(&mut shared().connected_events)
}

/// A controller went away since the last call.
pub(super) fn take_disconnected() -> u32 {
    std::mem::take(&mut shared().disconnected_events)
}

pub(super) fn is_connected() -> bool {
    shared().reading.connected != 0
}

/// Every pad on Xbox is an Xbox pad.
pub(super) fn style() -> GlyphStyle {
    GlyphStyle::Xbox
}

/// Plays a rumble's steps, one after the other, replacing what was playing.
pub(super) fn play(steps: Vec<Pulse>) {
    let (cb, first) = {
        let mut s = shared();
        s.steps = steps
            .into_iter()
            .map(|p| (p, Duration::from_millis(u64::from(p.millis))))
            .collect();
        s.step_until = None;
        (s.rumble_cb, advance(&mut s, Instant::now()))
    };
    if let Some((strong, weak)) = first {
        drive(cb, strong, weak);
    }
}

/// Moves to the next step once the current one is over; `Some` when the motors change.
fn advance(s: &mut Shared, now: Instant) -> Option<(f32, f32)> {
    if s.step_until.is_some_and(|until| now < until) {
        return None;
    }
    match s.steps.pop_front() {
        Some((pulse, length)) => {
            s.step_until = Some(now + length);
            Some((pulse.strong, pulse.weak))
        }
        None if s.step_until.take().is_some() => Some((0.0, 0.0)),
        None => None,
    }
}

/// Once per loop iteration: the next step of the rumble, or silence when it ended.
pub(super) fn tick() {
    let (cb, change) = {
        let mut s = shared();
        (s.rumble_cb, advance(&mut s, Instant::now()))
    };
    if let Some((strong, weak)) = change {
        drive(cb, strong, weak);
    }
}

/// Stops the motors now.
pub(super) fn stop_vibration() {
    let cb = {
        let mut s = shared();
        s.steps.clear();
        s.step_until = None;
        s.rumble_cb
    };
    drive(cb, 0.0, 0.0);
}
