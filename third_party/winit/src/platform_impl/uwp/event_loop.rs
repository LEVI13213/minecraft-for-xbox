use std::cell::Cell;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::Instant;

use smol_str::SmolStr;

use crate::dpi::{PhysicalPosition, PhysicalSize};
use crate::error::EventLoopError;
use crate::event::{
    self, ElementState, InnerSizeWriter, KeyEvent, MouseButton, MouseScrollDelta, StartCause,
    TouchPhase,
};
use crate::event_loop::{self, ControlFlow, DeviceEvents};
use crate::keyboard::{
    Key, KeyCode, KeyLocation, ModifiersState, NamedKey, NativeKey, NativeKeyCode, PhysicalKey,
};
use crate::platform::uwp::{core_window_lock, event_queue, push_event, UwpEvent};
use crate::window::{
    CustomCursor as RootCustomCursor, CustomCursorSource, Theme, WindowId as RootWindowId,
};

use super::{
    DeviceId, KeyEventExtra, MonitorHandle, PlatformSpecificEventLoopAttributes, WindowId,
};

fn vk_to_key(vk: u32) -> (PhysicalKey, Key) {
    let (code, key) = match vk {
        0x08 => (KeyCode::Backspace, Key::Named(NamedKey::Backspace)),
        0x09 => (KeyCode::Tab, Key::Named(NamedKey::Tab)),
        0x0D => (KeyCode::Enter, Key::Named(NamedKey::Enter)),
        0x10 | 0xA0 => (KeyCode::ShiftLeft, Key::Named(NamedKey::Shift)),
        0xA1 => (KeyCode::ShiftRight, Key::Named(NamedKey::Shift)),
        0x11 | 0xA2 => (KeyCode::ControlLeft, Key::Named(NamedKey::Control)),
        0xA3 => (KeyCode::ControlRight, Key::Named(NamedKey::Control)),
        0x12 | 0xA4 => (KeyCode::AltLeft, Key::Named(NamedKey::Alt)),
        0xA5 => (KeyCode::AltRight, Key::Named(NamedKey::Alt)),
        0x14 => (KeyCode::CapsLock, Key::Named(NamedKey::CapsLock)),
        0x2D => (KeyCode::Insert, Key::Named(NamedKey::Insert)),
        0x5B => (KeyCode::SuperLeft, Key::Named(NamedKey::Super)),
        0x5C => (KeyCode::SuperRight, Key::Named(NamedKey::Super)),
        0x60..=0x69 => {
            let d = (vk - 0x60) as u8;
            let kc = match d {
                0 => KeyCode::Numpad0,
                1 => KeyCode::Numpad1,
                2 => KeyCode::Numpad2,
                3 => KeyCode::Numpad3,
                4 => KeyCode::Numpad4,
                5 => KeyCode::Numpad5,
                6 => KeyCode::Numpad6,
                7 => KeyCode::Numpad7,
                8 => KeyCode::Numpad8,
                _ => KeyCode::Numpad9,
            };
            let ch = char::from(b'0' + d);
            (kc, Key::Character(SmolStr::new_inline(&ch.to_string())))
        }
        0xBA => (KeyCode::Semicolon, Key::Character(SmolStr::new_inline(";"))),
        0xBB => (KeyCode::Equal, Key::Character(SmolStr::new_inline("="))),
        0xBC => (KeyCode::Comma, Key::Character(SmolStr::new_inline(","))),
        0xBD => (KeyCode::Minus, Key::Character(SmolStr::new_inline("-"))),
        0xBE => (KeyCode::Period, Key::Character(SmolStr::new_inline("."))),
        0xBF => (KeyCode::Slash, Key::Character(SmolStr::new_inline("/"))),
        0xC0 => (KeyCode::Backquote, Key::Character(SmolStr::new_inline("`"))),
        0xDB => (KeyCode::BracketLeft, Key::Character(SmolStr::new_inline("["))),
        0xDC => (KeyCode::Backslash, Key::Character(SmolStr::new_inline("\\"))),
        0xDD => (KeyCode::BracketRight, Key::Character(SmolStr::new_inline("]"))),
        0xDE => (KeyCode::Quote, Key::Character(SmolStr::new_inline("'"))),
        0x1B => (KeyCode::Escape, Key::Named(NamedKey::Escape)),
        0x20 => (KeyCode::Space, Key::Named(NamedKey::Space)),
        0x21 => (KeyCode::PageUp, Key::Named(NamedKey::PageUp)),
        0x22 => (KeyCode::PageDown, Key::Named(NamedKey::PageDown)),
        0x23 => (KeyCode::End, Key::Named(NamedKey::End)),
        0x24 => (KeyCode::Home, Key::Named(NamedKey::Home)),
        0x25 => (KeyCode::ArrowLeft, Key::Named(NamedKey::ArrowLeft)),
        0x26 => (KeyCode::ArrowUp, Key::Named(NamedKey::ArrowUp)),
        0x27 => (KeyCode::ArrowRight, Key::Named(NamedKey::ArrowRight)),
        0x28 => (KeyCode::ArrowDown, Key::Named(NamedKey::ArrowDown)),
        0x2E => (KeyCode::Delete, Key::Named(NamedKey::Delete)),
        0x30..=0x39 => {
            let d = (vk - 0x30) as u8;
            let kc = match d {
                0 => KeyCode::Digit0,
                1 => KeyCode::Digit1,
                2 => KeyCode::Digit2,
                3 => KeyCode::Digit3,
                4 => KeyCode::Digit4,
                5 => KeyCode::Digit5,
                6 => KeyCode::Digit6,
                7 => KeyCode::Digit7,
                8 => KeyCode::Digit8,
                _ => KeyCode::Digit9,
            };
            let ch = char::from(b'0' + d);
            (kc, Key::Character(SmolStr::new_inline(&ch.to_string())))
        }
        0x41..=0x5A => {
            let offset = (vk - 0x41) as u8;
            let kc = match offset {
                0 => KeyCode::KeyA,
                1 => KeyCode::KeyB,
                2 => KeyCode::KeyC,
                3 => KeyCode::KeyD,
                4 => KeyCode::KeyE,
                5 => KeyCode::KeyF,
                6 => KeyCode::KeyG,
                7 => KeyCode::KeyH,
                8 => KeyCode::KeyI,
                9 => KeyCode::KeyJ,
                10 => KeyCode::KeyK,
                11 => KeyCode::KeyL,
                12 => KeyCode::KeyM,
                13 => KeyCode::KeyN,
                14 => KeyCode::KeyO,
                15 => KeyCode::KeyP,
                16 => KeyCode::KeyQ,
                17 => KeyCode::KeyR,
                18 => KeyCode::KeyS,
                19 => KeyCode::KeyT,
                20 => KeyCode::KeyU,
                21 => KeyCode::KeyV,
                22 => KeyCode::KeyW,
                23 => KeyCode::KeyX,
                24 => KeyCode::KeyY,
                _ => KeyCode::KeyZ,
            };
            let ch = char::from(b'a' + offset);
            (kc, Key::Character(SmolStr::new_inline(&ch.to_string())))
        }
        0x70 => (KeyCode::F1, Key::Named(NamedKey::F1)),
        0x71 => (KeyCode::F2, Key::Named(NamedKey::F2)),
        0x72 => (KeyCode::F3, Key::Named(NamedKey::F3)),
        0x73 => (KeyCode::F4, Key::Named(NamedKey::F4)),
        0x74 => (KeyCode::F5, Key::Named(NamedKey::F5)),
        0x75 => (KeyCode::F6, Key::Named(NamedKey::F6)),
        0x76 => (KeyCode::F7, Key::Named(NamedKey::F7)),
        0x77 => (KeyCode::F8, Key::Named(NamedKey::F8)),
        0x78 => (KeyCode::F9, Key::Named(NamedKey::F9)),
        0x79 => (KeyCode::F10, Key::Named(NamedKey::F10)),
        0x7A => (KeyCode::F11, Key::Named(NamedKey::F11)),
        0x7B => (KeyCode::F12, Key::Named(NamedKey::F12)),
        _ => {
            return (
                PhysicalKey::Unidentified(NativeKeyCode::Windows(vk as u16)),
                Key::Unidentified(NativeKey::Windows(vk as u16)),
            );
        }
    };
    (PhysicalKey::Code(code), key)
}

/// The modifier a virtual key is, if it is one.
fn modifier_of(vk: u32) -> Option<ModifiersState> {
    match vk {
        0x10 | 0xA0 | 0xA1 => Some(ModifiersState::SHIFT),
        0x11 | 0xA2 | 0xA3 => Some(ModifiersState::CONTROL),
        0x12 | 0xA4 | 0xA5 => Some(ModifiersState::ALT),
        0x5B | 0x5C => Some(ModifiersState::SUPER),
        _ => None,
    }
}

pub struct EventLoop<T: 'static> {
    window_target: event_loop::ActiveEventLoop,
    user_events_sender: mpsc::Sender<T>,
    user_events_receiver: mpsc::Receiver<T>,
}

impl<T: 'static> EventLoop<T> {
    pub(crate) fn new(_: &PlatformSpecificEventLoopAttributes) -> Result<Self, EventLoopError> {
        let (user_events_sender, user_events_receiver) = mpsc::channel();
        Ok(Self {
            window_target: event_loop::ActiveEventLoop {
                p: ActiveEventLoop {
                    control_flow: Cell::new(ControlFlow::default()),
                    exit: Cell::new(false),
                    creates: Mutex::new(VecDeque::new()),
                    redraws: Arc::new(Mutex::new(VecDeque::new())),
                    destroys: Arc::new(Mutex::new(VecDeque::new())),
                    focused: Arc::new(AtomicBool::new(true)),
                },
                _marker: std::marker::PhantomData,
            },
            user_events_sender,
            user_events_receiver,
        })
    }

    pub fn run<F>(self, mut event_handler: F) -> Result<(), EventLoopError>
    where
        F: FnMut(event::Event<T>, &event_loop::ActiveEventLoop),
    {
        let mut start_cause = StartCause::Init;
        let mut active_window: Option<WindowId> = None;
        let mut modifiers = ModifiersState::empty();
        let mut last_pointer: Option<(f64, f64)> = None;

        loop {
            event_handler(event::Event::NewEvents(start_cause), &self.window_target);

            if start_cause == StartCause::Init {
                event_handler(event::Event::Resumed, &self.window_target);
            }

            while let Some(window_id) = {
                let mut creates = self.window_target.p.creates.lock().unwrap_or_else(|e| e.into_inner());
                creates.pop_front()
            } {
                active_window = Some(window_id);
                let (w, h) = {
                    let s = core_window_lock().lock().unwrap_or_else(|e| e.into_inner());
                    (s.width, s.height)
                };
                event_handler(
                    event::Event::WindowEvent {
                        window_id: RootWindowId(window_id),
                        event: event::WindowEvent::Resized(PhysicalSize::new(w, h)),
                    },
                    &self.window_target,
                );
                event_handler(
                    event::Event::WindowEvent {
                        window_id: RootWindowId(window_id),
                        event: event::WindowEvent::Focused(true),
                    },
                    &self.window_target,
                );
            }

            while let Some(destroy_id) = {
                let mut destroys = self.window_target.p.destroys.lock().unwrap_or_else(|e| e.into_inner());
                destroys.pop_front()
            } {
                if active_window == Some(destroy_id) {
                    active_window = None;
                }
                event_handler(
                    event::Event::WindowEvent {
                        window_id: RootWindowId(destroy_id),
                        event: event::WindowEvent::Destroyed,
                    },
                    &self.window_target,
                );
            }

            let pending: Vec<UwpEvent> = {
                let (lock, _) = event_queue();
                let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
                q.drain(..).collect()
            };

            let wid = active_window.unwrap_or_else(|| {
                let ptr = core_window_lock().lock().unwrap_or_else(|e| e.into_inner()).ptr;
                if ptr != 0 { WindowId { id: ptr as u64 } } else { WindowId::dummy() }
            });

            for ev in pending {
                match ev {
                    UwpEvent::Resized { width, height, scale_factor } => {
                        let new_inner = Arc::new(Mutex::new(PhysicalSize::new(width, height)));
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::ScaleFactorChanged {
                                    scale_factor,
                                    inner_size_writer: InnerSizeWriter::new(Arc::downgrade(&new_inner)),
                                },
                            },
                            &self.window_target,
                        );
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::Resized(PhysicalSize::new(width, height)),
                            },
                            &self.window_target,
                        );
                    }
                    UwpEvent::Focused(focused) => {
                        if !focused && !modifiers.is_empty() {
                            modifiers = ModifiersState::empty();
                            event_handler(
                                event::Event::WindowEvent {
                                    window_id: RootWindowId(wid),
                                    event: event::WindowEvent::ModifiersChanged(modifiers.into()),
                                },
                                &self.window_target,
                            );
                        }
                        self.window_target.p.focused.store(focused, Ordering::Relaxed);
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::Focused(focused),
                            },
                            &self.window_target,
                        );
                    }
                    UwpEvent::Suspended => {
                        event_handler(event::Event::Suspended, &self.window_target);
                    }
                    UwpEvent::Resumed => {
                        event_handler(event::Event::Resumed, &self.window_target);
                    }
                    UwpEvent::CloseRequested => {
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::CloseRequested,
                            },
                            &self.window_target,
                        );
                    }
                    UwpEvent::RedrawRequested => {
                        let mut redraws = self.window_target.p.redraws.lock().unwrap_or_else(|e| e.into_inner());
                        if !redraws.contains(&wid) {
                            redraws.push_back(wid);
                        }
                    }
                    UwpEvent::Key { virtual_key, pressed, repeat } => {
                        let (physical_key, logical_key) = vk_to_key(virtual_key);
                        if let Some(flag) = modifier_of(virtual_key) {
                            let mut next = modifiers;
                            next.set(flag, pressed);
                            if next != modifiers {
                                modifiers = next;
                                event_handler(
                                    event::Event::WindowEvent {
                                        window_id: RootWindowId(wid),
                                        event: event::WindowEvent::ModifiersChanged(modifiers.into()),
                                    },
                                    &self.window_target,
                                );
                            }
                        }
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::KeyboardInput {
                                    device_id: crate::event::DeviceId(DeviceId),
                                    event: KeyEvent {
                                        physical_key,
                                        logical_key: logical_key.clone(),
                                        text: None,
                                        location: KeyLocation::Standard,
                                        state: if pressed { ElementState::Pressed } else { ElementState::Released },
                                        repeat,
                                        platform_specific: KeyEventExtra {
                                            key_without_modifiers: logical_key,
                                            text_with_all_modifiers: None,
                                        },
                                    },
                                    is_synthetic: false,
                                },
                            },
                            &self.window_target,
                        );
                    }
                    // Control characters (Backspace, Enter, Tab, Esc) come as keys already.
                    UwpEvent::Character(ch) if ch.is_control() => {}
                    UwpEvent::Character(ch) => {
                        let text = SmolStr::new_inline(&ch.to_string());
                        let logical_key = Key::Character(text.clone());
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::KeyboardInput {
                                    device_id: crate::event::DeviceId(DeviceId),
                                    event: KeyEvent {
                                        physical_key: PhysicalKey::Unidentified(NativeKeyCode::Unidentified),
                                        logical_key: logical_key.clone(),
                                        text: Some(text.clone()),
                                        location: KeyLocation::Standard,
                                        state: ElementState::Pressed,
                                        repeat: false,
                                        platform_specific: KeyEventExtra {
                                            key_without_modifiers: logical_key,
                                            text_with_all_modifiers: Some(text),
                                        },
                                    },
                                    is_synthetic: false,
                                },
                            },
                            &self.window_target,
                        );
                    }
                    UwpEvent::PointerMoved { x, y } => {
                        // Mouse look reads relative motion (`DeviceEvent::MouseMotion`): a
                        // CoreWindow pointer has positions only, so the motion is their difference.
                        if let Some((px, py)) = last_pointer.replace((x, y)) {
                            if x != px || y != py {
                                event_handler(
                                    event::Event::DeviceEvent {
                                        device_id: crate::event::DeviceId(DeviceId),
                                        event: event::DeviceEvent::MouseMotion {
                                            delta: (x - px, y - py),
                                        },
                                    },
                                    &self.window_target,
                                );
                            }
                        }
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::CursorMoved {
                                    device_id: crate::event::DeviceId(DeviceId),
                                    position: PhysicalPosition::new(x, y),
                                },
                            },
                            &self.window_target,
                        );
                    }
                    UwpEvent::PointerButton { button, pressed } => {
                        let btn = match button {
                            0 => MouseButton::Left,
                            1 => MouseButton::Right,
                            2 => MouseButton::Middle,
                            n => MouseButton::Other(n as u16),
                        };
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::MouseInput {
                                    device_id: crate::event::DeviceId(DeviceId),
                                    state: if pressed { ElementState::Pressed } else { ElementState::Released },
                                    button: btn,
                                },
                            },
                            &self.window_target,
                        );
                    }
                    UwpEvent::PointerWheel { delta_x, delta_y } => {
                        event_handler(
                            event::Event::WindowEvent {
                                window_id: RootWindowId(wid),
                                event: event::WindowEvent::MouseWheel {
                                    device_id: crate::event::DeviceId(DeviceId),
                                    delta: MouseScrollDelta::LineDelta(delta_x, delta_y),
                                    phase: TouchPhase::Moved,
                                },
                            },
                            &self.window_target,
                        );
                    }
                }
            }

            while let Ok(event) = self.user_events_receiver.try_recv() {
                event_handler(event::Event::UserEvent(event), &self.window_target);
            }

            while let Some(window_id) = {
                let mut redraws = self.window_target.p.redraws.lock().unwrap_or_else(|e| e.into_inner());
                redraws.pop_front()
            } {
                event_handler(
                    event::Event::WindowEvent {
                        window_id: RootWindowId(window_id),
                        event: event::WindowEvent::RedrawRequested,
                    },
                    &self.window_target,
                );
            }

            event_handler(event::Event::AboutToWait, &self.window_target);

            if self.window_target.p.exiting() {
                break;
            }

            let requested_resume = match self.window_target.p.control_flow() {
                ControlFlow::Poll => {
                    start_cause = StartCause::Poll;
                    continue;
                }
                ControlFlow::Wait => None,
                ControlFlow::WaitUntil(instant) => Some(instant),
            };

            let start = Instant::now();
            let (lock, cvar) = event_queue();
            let queue = lock.lock().unwrap_or_else(|e| e.into_inner());
            if queue.is_empty() {
                match requested_resume {
                    Some(deadline) => {
                        if let Some(dur) = deadline.checked_duration_since(start) {
                            let _ = cvar.wait_timeout(queue, dur);
                            start_cause = StartCause::ResumeTimeReached {
                                start,
                                requested_resume: deadline,
                            };
                        } else {
                            start_cause = StartCause::ResumeTimeReached {
                                start,
                                requested_resume: deadline,
                            };
                        }
                    }
                    None => {
                        drop(cvar.wait(queue));
                        start_cause = StartCause::WaitCancelled {
                            start,
                            requested_resume: None,
                        };
                    }
                }
            } else {
                start_cause = StartCause::WaitCancelled {
                    start,
                    requested_resume,
                };
            }
        }

        event_handler(event::Event::LoopExiting, &self.window_target);
        Ok(())
    }

    pub fn window_target(&self) -> &event_loop::ActiveEventLoop {
        &self.window_target
    }

    pub fn create_proxy(&self) -> EventLoopProxy<T> {
        EventLoopProxy {
            user_events_sender: self.user_events_sender.clone(),
        }
    }
}

pub struct EventLoopProxy<T: 'static> {
    user_events_sender: mpsc::Sender<T>,
}

impl<T> EventLoopProxy<T> {
    pub fn send_event(&self, event: T) -> Result<(), event_loop::EventLoopClosed<T>> {
        self.user_events_sender
            .send(event)
            .map_err(|mpsc::SendError(x)| event_loop::EventLoopClosed(x))?;
        push_event(UwpEvent::RedrawRequested);
        Ok(())
    }
}

impl<T> Clone for EventLoopProxy<T> {
    fn clone(&self) -> Self {
        Self {
            user_events_sender: self.user_events_sender.clone(),
        }
    }
}

impl<T> Unpin for EventLoopProxy<T> {}

pub struct ActiveEventLoop {
    control_flow: Cell<ControlFlow>,
    exit: Cell<bool>,
    pub(super) creates: Mutex<VecDeque<WindowId>>,
    pub(super) redraws: Arc<Mutex<VecDeque<WindowId>>>,
    pub(super) destroys: Arc<Mutex<VecDeque<WindowId>>>,
    pub(super) focused: Arc<AtomicBool>,
}

impl ActiveEventLoop {
    pub fn create_custom_cursor(&self, source: CustomCursorSource) -> RootCustomCursor {
        let _ = source.inner;
        RootCustomCursor {
            inner: super::PlatformCustomCursor,
        }
    }

    pub fn primary_monitor(&self) -> Option<MonitorHandle> {
        Some(MonitorHandle)
    }

    pub fn available_monitors(&self) -> VecDeque<MonitorHandle> {
        let mut v = VecDeque::with_capacity(1);
        v.push_back(MonitorHandle);
        v
    }

    #[inline]
    pub fn listen_device_events(&self, _allowed: DeviceEvents) {}

    #[cfg(feature = "rwh_05")]
    #[inline]
    pub fn raw_display_handle_rwh_05(&self) -> rwh_05::RawDisplayHandle {
        rwh_05::RawDisplayHandle::Windows(rwh_05::WindowsDisplayHandle::empty())
    }

    #[inline]
    pub fn system_theme(&self) -> Option<Theme> {
        Some(Theme::Dark)
    }

    #[cfg(feature = "rwh_06")]
    #[inline]
    pub fn raw_display_handle_rwh_06(
        &self,
    ) -> Result<rwh_06::RawDisplayHandle, rwh_06::HandleError> {
        Ok(rwh_06::RawDisplayHandle::Windows(
            rwh_06::WindowsDisplayHandle::new(),
        ))
    }

    pub fn set_control_flow(&self, control_flow: ControlFlow) {
        self.control_flow.set(control_flow)
    }

    pub fn control_flow(&self) -> ControlFlow {
        self.control_flow.get()
    }

    pub(crate) fn exit(&self) {
        self.exit.set(true);
    }

    pub(crate) fn exiting(&self) -> bool {
        self.exit.get()
    }

    pub(crate) fn owned_display_handle(&self) -> OwnedDisplayHandle {
        OwnedDisplayHandle
    }
}

#[derive(Clone)]
pub(crate) struct OwnedDisplayHandle;

impl OwnedDisplayHandle {
    #[cfg(feature = "rwh_05")]
    #[inline]
    pub fn raw_display_handle_rwh_05(&self) -> rwh_05::RawDisplayHandle {
        rwh_05::WindowsDisplayHandle::empty().into()
    }

    #[cfg(feature = "rwh_06")]
    #[inline]
    pub fn raw_display_handle_rwh_06(
        &self,
    ) -> Result<rwh_06::RawDisplayHandle, rwh_06::HandleError> {
        Ok(rwh_06::WindowsDisplayHandle::new().into())
    }
}
