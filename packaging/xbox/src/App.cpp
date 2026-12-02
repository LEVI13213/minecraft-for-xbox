// Horizon on Xbox Series S: the C++/WinRT CoreWindow shell around the Rust game.
//
// It owns what only a UWP process can do: the CoreApplication view, the window events, the
// suspend/resume deferral, the Windows.Gaming.Input pad polling and its vibration motors. All
// of it is forwarded through the C ABI in horizon_xbox.h; the game runs on its own thread.
// ---------------------------------------------------------------------------------------------
// GDK on-screen-keyboard probe.
//
// See NATIVE_IME_RESEARCH.md §4: GDK's XGameUiShowTextEntryAsync (which shows the console OSK) is a
// WinRT component of xgameruntime.dll, "Windows.Gaming.UI.XGameUiShowTextEntryAsync", and its flat
// XGameUI.h entry points are gone from current GDK. Activating the component by name does not need
// xgameruntime.lib, so this asks the OS activation store once whether the class exists for this package.
// LOG ONLY: it must never be what shows the keyboard, and it changes no return values.
#define HORIZON_TRY_GDK_OSK 1

#include <windows.h>
// RoActivateInstance / HStringReference for the HORIZON_TRY_GDK_OSK probe below (GDK OSK section, §4).
#include <roapi.h>
#include <hstring.h> // WindowsCreateString / WindowsDeleteString

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <mutex>
#include <string>
#include <thread>

#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.ApplicationModel.Activation.h>
#include <winrt/Windows.ApplicationModel.Core.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Gaming.Input.h>
#include <winrt/Windows.Graphics.Display.h>
#include <winrt/Windows.Graphics.Display.Core.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.System.h>
#include <winrt/Windows.System.Display.h>
#include <winrt/Windows.UI.Core.h>
#include <winrt/Windows.UI.Input.h>
#include <winrt/Windows.UI.ViewManagement.h>
#include <winrt/Windows.UI.Text.Core.h>

#include "horizon_xbox.h"
#include "App.g.h"

using namespace winrt;
using namespace winrt::Windows::ApplicationModel;
using namespace winrt::Windows::ApplicationModel::Core;
using namespace winrt::Windows::Foundation;
using namespace winrt::Windows::Gaming::Input;
using namespace winrt::Windows::UI::Core;

namespace {

// ---------------------------------------------------------------------------------------------
// Breadcrumbs in LocalState\horizon-xbox-shell.log.
//
// A UWP app that dies before its view runs is reported by the console only as
// E_APPLICATION_ACTIVATION_EXEC_FAILURE (0x8027025B, "failed to launch the application"), with no
// hint of where it stopped. The log is readable from the console's file API
// (/api/filesystem/apps/file?knownfolderid=LocalAppData&path=\LocalState), so every step of the
// startup writes a line here. The game writes its own log beside it.
// ---------------------------------------------------------------------------------------------

std::mutex g_log_lock;
std::wstring g_log_path;

std::wstring wide(winrt::hstring const& text) { return std::wstring(text.c_str()); }
std::wstring wide(std::string const& utf8) { return std::wstring(winrt::to_hstring(utf8).c_str()); }

std::wstring local_state_dir() {
    try {
        return std::wstring(winrt::Windows::Storage::ApplicationData::Current().LocalFolder().Path());
    } catch (...) {
        return {};
    }
}

void shell_log(std::wstring const& line) {
    std::lock_guard<std::mutex> guard(g_log_lock);
    if (g_log_path.empty()) {
        auto dir = local_state_dir();
        if (dir.empty()) return;
        g_log_path = dir + L"\\horizon-xbox-shell.log";
    }
    FILE* file = nullptr;
    if (::_wfopen_s(&file, g_log_path.c_str(), L"a, ccs=UTF-8") == 0 && file != nullptr) {
        std::fputws(line.c_str(), file);
        std::fputws(L"\n", file);
        std::fclose(file);
    }
}

std::wstring hex(winrt::hresult code) {
    wchar_t buffer[16]{};
    swprintf(buffer, 16, L"0x%08X", static_cast<uint32_t>(code.value));
    return buffer;
}

void shell_log_hresult(std::wstring const& what, winrt::hresult_error const& error) {
    shell_log(what + L" failed: " + hex(error.code()) + L" " + wide(error.message()));
}

// ---------------------------------------------------------------------------------------------
// Native fault breadcrumbs on the game thread.
//
// A UWP app that faults (an access violation, a fast-fail from the CRT or the allocator, a
// breakpoint from abort()) dies with no managed trace and no crash report: the console only
// reports the activation as failed, and nothing the Rust side logged survives it (its logger
// hands records to a writer thread, and panic_abort kills the process the moment the hook
// returns). The exception-handler APIs (AddVectoredExceptionHandler, SetUnhandledExceptionFilter)
// are desktop-only header surface, but structured exception handling itself is always there:
// this wraps the game entry in __try/__except and writes the faulting code, address and module
// into horizon-xbox-shell.log before the process goes, so a silent death becomes a line to read.
// ---------------------------------------------------------------------------------------------
std::wstring module_of(void* address) {
    HMODULE module = nullptr;
    if (::GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            reinterpret_cast<LPCWSTR>(address),
            &module)) {
        wchar_t name[MAX_PATH]{};
        if (::GetModuleFileNameW(module, name, MAX_PATH) > 0) {
            return name;
        }
    }
    return L"?";
}

void log_exception(wchar_t const* what, unsigned int code, void* address) {
    wchar_t line[768];
    swprintf(
        line,
        768,
        L"%s: code 0x%08X at %p in %s (thread %lu)",
        what,
        code,
        address,
        module_of(address).c_str(),
        ::GetCurrentThreadId());
    shell_log(line);
}

int game_exception_filter(unsigned int code, EXCEPTION_POINTERS* info) {
    void* address = info != nullptr && info->ExceptionRecord != nullptr
                        ? info->ExceptionRecord->ExceptionAddress
                        : nullptr;
    log_exception(L"!!! exception on the game thread", code, address);
    return EXCEPTION_EXECUTE_HANDLER;
}

// Only pointers cross this boundary: __try cannot appear in a function that also needs object
// unwinding (C2712), and the C ABI entry takes nothing but two strings.
void run_game(const char* home, const char* bundled) {
    __try {
        horizon_xbox_main(home, bundled);
    } __except (game_exception_filter(GetExceptionCode(), GetExceptionInformation())) {
    }
}

typedef LONG(WINAPI* HorizonVectoredHandler)(EXCEPTION_POINTERS*);

// A graphics driver probes with faults it handles itself, and each probe arrives here first; the
// cap keeps a flood of those from filling the log or slowing the start down. The fatal fault is
// the last line either way.
std::atomic<int> g_exceptions_logged{0};

LONG WINAPI horizon_vectored_handler(EXCEPTION_POINTERS* info) {
    if (info == nullptr || info->ExceptionRecord == nullptr) {
        return EXCEPTION_CONTINUE_SEARCH;
    }
    // 0xE06D7363 is a C++ exception (WinRT raises one for every failed call) and 0x40080201 the
    // WinRT originate-error record: ordinary control flow, not a crash.
    DWORD code = info->ExceptionRecord->ExceptionCode;
    if (code == 0xE06D7363 || code == 0x40080201) {
        return EXCEPTION_CONTINUE_SEARCH;
    }
    if (g_exceptions_logged.fetch_add(1) < 64) {
        log_exception(
            L"!!! native exception (first chance)",
            code,
            info->ExceptionRecord->ExceptionAddress);
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

// The UWP headers do not declare AddVectoredExceptionHandler (desktop-only surface), so it is
// resolved by name. A vector, unlike the __try/__except above, sees faults on every thread,
// including the ones the game spawns itself.
void install_vectored_handler() {
    HMODULE kernelbase = ::GetModuleHandleW(L"kernelbase.dll");
    if (kernelbase == nullptr) {
        shell_log(L"no kernelbase.dll: faults on other threads will not be logged");
        return;
    }
    auto add = reinterpret_cast<void*(WINAPI*)(unsigned long, HorizonVectoredHandler)>(
        ::GetProcAddress(kernelbase, "AddVectoredExceptionHandler"));
    if (add == nullptr) {
        shell_log(L"AddVectoredExceptionHandler is not exported: only the game thread is covered");
        return;
    }
    void* installed = add(1, &horizon_vectored_handler);
    shell_log(installed != nullptr ? L"vectored exception handler installed"
                                  : L"vectored exception handler refused");
}

// ---------------------------------------------------------------------------------------------
// Pad: polled on its own thread, the first connected pad is the player's.
// ---------------------------------------------------------------------------------------------

std::mutex g_pad_lock;
Gamepad g_pad{nullptr};
std::atomic<bool> g_running{true};
std::atomic<bool> g_game_done{false};

std::string to_utf8(hstring const& text) {
    return winrt::to_string(text);
}

uint32_t map_buttons(GamepadButtons b) {
    auto has = [&](GamepadButtons f) { return (b & f) == f; };
    uint32_t bits = 0;
    if (has(GamepadButtons::A)) bits |= 1u << 0;
    if (has(GamepadButtons::B)) bits |= 1u << 1;
    if (has(GamepadButtons::X)) bits |= 1u << 2;
    if (has(GamepadButtons::Y)) bits |= 1u << 3;
    if (has(GamepadButtons::LeftShoulder)) bits |= 1u << 4;
    if (has(GamepadButtons::RightShoulder)) bits |= 1u << 5;
    if (has(GamepadButtons::View)) bits |= 1u << 8;
    if (has(GamepadButtons::Menu)) bits |= 1u << 9;
    if (has(GamepadButtons::LeftThumbstick)) bits |= 1u << 10;
    if (has(GamepadButtons::RightThumbstick)) bits |= 1u << 11;
    if (has(GamepadButtons::DPadUp)) bits |= 1u << 12;
    if (has(GamepadButtons::DPadDown)) bits |= 1u << 13;
    if (has(GamepadButtons::DPadLeft)) bits |= 1u << 14;
    if (has(GamepadButtons::DPadRight)) bits |= 1u << 15;
    return bits;
}

// Called by the game thread: the pad's motors, 0..1 each.
void rumble(float low, float high, float left_trigger, float right_trigger) {
    std::lock_guard<std::mutex> guard(g_pad_lock);
    if (!g_pad) return;
    try {
        GamepadVibration v{};
        v.LeftMotor = low;
        v.RightMotor = high;
        v.LeftTrigger = left_trigger;
        v.RightTrigger = right_trigger;
        g_pad.Vibration(v);
    } catch (...) {
        // The pad went away between the check and the call.
    }
}

void poll_pad_forever() {
    init_apartment(apartment_type::multi_threaded);
    while (g_running.load(std::memory_order_relaxed)) {
        HorizonXboxGamepadReading out{};
        try {
            auto pads = Gamepad::Gamepads();
            Gamepad chosen{nullptr};
            {
                std::lock_guard<std::mutex> guard(g_pad_lock);
                // Keep the pad in use while it stays connected; else take the first one.
                bool still_there = false;
                for (auto const& p : pads) {
                    if (g_pad && p == g_pad) {
                        still_there = true;
                        break;
                    }
                }
                if (!still_there) g_pad = pads.Size() > 0 ? pads.GetAt(0) : Gamepad{nullptr};
                chosen = g_pad;
            }
            if (chosen) {
                GamepadReading r = chosen.GetCurrentReading();
                out.connected = 1;
                out.buttons = map_buttons(r.Buttons);
                out.left_x = static_cast<float>(r.LeftThumbstickX);
                out.left_y = static_cast<float>(r.LeftThumbstickY);
                out.right_x = static_cast<float>(r.RightThumbstickX);
                out.right_y = static_cast<float>(r.RightThumbstickY);
                out.left_trigger = static_cast<float>(r.LeftTrigger);
                out.right_trigger = static_cast<float>(r.RightTrigger);
            }
        } catch (...) {
            out = HorizonXboxGamepadReading{};
        }
        horizon_xbox_update_gamepad(out);
        std::this_thread::sleep_for(std::chrono::milliseconds(4));
    }
}

}  // namespace

// ---------------------------------------------------------------------------------------------
// IME (system keyboard) using CoreTextEditContext + InputPane.
// The game thread calls horizon_xbox_show_ime() / horizon_xbox_ime_pending() / horizon_xbox_get_ime_result().
// These forward to the UI thread via CoreWindow::Dispatcher.
// ---------------------------------------------------------------------------------------------
namespace {

std::mutex g_ime_lock;
winrt::Windows::UI::Text::Core::CoreTextEditContext g_edit_context{nullptr};
winrt::Windows::UI::ViewManagement::InputPane g_input_pane{nullptr};
winrt::Windows::UI::Core::CoreDispatcher g_ui_dispatcher{nullptr};
std::string g_ime_pending_text;
bool g_ime_has_result = false;
bool g_ime_active = false;

// HORIZON_TRY_GDK_OSK. See NATIVE_IME_RESEARCH.md §4 (GDK OSK). Probe only: the log line
// is not a return value and g_edit_context is untouched. RoActivateInstance, HStringReference and
// IInspectable are global: the using-directives at the top of this file do not pull in a member of them.
void gdk_osk_probe_once() {
#if defined(HORIZON_TRY_GDK_OSK)
    // .probe: log-only, see NATIVE_IME_RESEARCH.md §4
    static bool probed = false;
    if (probed) return;
    probed = true;
    // RID is the class name, as an HSTRING: the activation store wants the instance.
    HSTRING class_name = nullptr;
    HRESULT hr = ::WindowsCreateString(
        L"Windows.Gaming.UI.XGameUiShowTextEntryAsync",
        static_cast<UINT32>(43), &class_name);
    if (SUCCEEDED(hr)) {
        ::IActivationFactory* instance = nullptr;
        hr = ::RoGetActivationFactory(class_name, ::IID_IActivationFactory,
                                      reinterpret_cast<void**>(&instance));
        if (instance) instance->Release();
        ::WindowsDeleteString(class_name);
    }
    wchar_t line[160]{};
    swprintf(line, 160,
             L"OSK probe: RoGetActivationFactory Windows.Gaming.UI.XGameUiShowTextEntryAsync -> 0x%08X",
             static_cast<unsigned>(hr));
    shell_log(line);
#endif
}

void ime_ensure_initialized(CoreWindow const& window) {
    std::lock_guard<std::mutex> guard(g_ime_lock);
    if (g_edit_context) return;
    gdk_osk_probe_once();
    try {
        g_ui_dispatcher = window.Dispatcher();
        auto manager = winrt::Windows::UI::Text::Core::CoreTextServicesManager::GetForCurrentView();
        g_edit_context = manager.CreateEditContext();
        g_input_pane = winrt::Windows::UI::ViewManagement::InputPane::GetForCurrentView();
        g_edit_context.InputPaneDisplayPolicy(winrt::Windows::UI::Text::Core::CoreTextInputPaneDisplayPolicy::Manual);
        // TextUpdating: called when the system keyboard produces text.
        g_edit_context.TextUpdating([](auto&&, winrt::Windows::UI::Text::Core::CoreTextTextUpdatingEventArgs const& args) {
            std::string utf8 = winrt::to_string(args.Text());
            std::lock_guard<std::mutex> guard(g_ime_lock);
            g_ime_pending_text = utf8;
            g_ime_has_result = true;
        });
        // LayoutRequested: not needed for our use case.
        shell_log(L"IME: CoreTextEditContext initialized");
    } catch (winrt::hresult_error const& e) {
        shell_log_hresult(L"IME init", e);
    }
}

bool ime_show_on_ui_thread(bool show, std::string const& initial_text, uint32_t max_len) {
    std::lock_guard<std::mutex> guard(g_ime_lock);
    if (!g_edit_context || !g_input_pane || !g_ui_dispatcher) return false;
    if (show) {
        if (g_ime_active) return true;
        g_edit_context.NotifyFocusEnter();
        g_input_pane.TryShow();
        g_ime_active = true;
        g_ime_pending_text.clear();
        g_ime_has_result = false;
        shell_log(L"IME: shown");
        return true;
    } else {
        if (!g_ime_active) return false;
        g_input_pane.TryHide();
        g_edit_context.NotifyFocusLeave();
        g_ime_active = false;
        shell_log(L"IME: hidden");
        return true;
    }
}

bool ime_pending_on_ui_thread() {
    std::lock_guard<std::mutex> guard(g_ime_lock);
    return g_ime_has_result;
}

uint32_t ime_get_result_on_ui_thread(char* out, uint32_t max_len) {
    std::lock_guard<std::mutex> guard(g_ime_lock);
    if (!g_ime_has_result || g_ime_pending_text.empty()) return 0;
    uint32_t len = static_cast<uint32_t>(g_ime_pending_text.size());
    if (len > max_len - 1) len = max_len - 1;
    if (out && len > 0) {
        std::memcpy(out, g_ime_pending_text.data(), len);
        out[len] = '\0';
    }
    g_ime_pending_text.clear();
    g_ime_has_result = false;
    return len;
}

}  // anonymous namespace

namespace winrt::Horizon::implementation {

// ---------------------------------------------------------------------------------------------
// The view (plain IFrameworkView; the runtime class App creates it)
// ---------------------------------------------------------------------------------------------

struct AppView : implements<AppView, IFrameworkView> {
    CoreWindow m_window{nullptr};
    double m_scale{1.0};
    std::thread m_game;
    std::thread m_pad;
    std::atomic<bool> m_suspended{false};

    void Initialize(CoreApplicationView const& view) {
        shell_log(L"AppView::Initialize");
        view.Activated([](auto&&, auto&&) {
            CoreWindow::GetForCurrentThread().Activate();
        });
        CoreApplication::Suspending([this](auto&&, SuspendingEventArgs const& args) {
            auto deferral = args.SuspendingOperation().GetDeferral();
            m_suspended = true;
            horizon_xbox_push_suspend();
            // The game saves the world and stops its audio on this event; the console gives a
            // suspending title a few seconds. Wait for the save, then let the console freeze us.
            std::this_thread::sleep_for(std::chrono::milliseconds(2000));
            deferral.Complete();
        });
        CoreApplication::Resuming([this](auto&&, auto&&) {
            m_suspended = false;
            horizon_xbox_push_resume();
        });
    }

    // The window's size in raw pixels: what the HDMI output runs at, else DIPs x scale.
    void size(uint32_t& width, uint32_t& height, double& scale) {
        auto bounds = m_window.Bounds();
        double dip_w = bounds.Width > 1.0f ? bounds.Width : 1920.0;
        double dip_h = bounds.Height > 1.0f ? bounds.Height : 1080.0;
        scale = 1.0;
        try {
            scale = static_cast<double>(
                winrt::Windows::Graphics::Display::DisplayInformation::GetForCurrentView().RawPixelsPerViewPixel());
        } catch (...) {
        }
        if (!(scale > 0.0)) scale = 1.0;
        width = static_cast<uint32_t>(std::lround(dip_w * scale));
        height = static_cast<uint32_t>(std::lround(dip_h * scale));
        try {
            auto mode = winrt::Windows::Graphics::Display::Core::HdmiDisplayInformation::GetForCurrentView()
                            .GetCurrentDisplayMode();
            uint32_t hw = mode.ResolutionWidthInRawPixels();
            uint32_t hh = mode.ResolutionHeightInRawPixels();
            if (hw >= 640 && hh >= 360) {
                width = hw;
                height = hh;
                scale = static_cast<double>(hw) / dip_w;
            }
        } catch (...) {
        }
        m_scale = scale;
    }

    void SetWindow(CoreWindow const& window) {
        m_window = window;
        shell_log(L"AppView::SetWindow");

        try {
            using namespace winrt::Windows::UI::ViewManagement;
            auto view = ApplicationView::GetForCurrentView();
            view.SetDesiredBoundsMode(ApplicationViewBoundsMode::UseCoreWindow);
            view.TryEnterFullScreenMode();
        } catch (...) {
        }
        try {
            // The pad's B button must not close the app through back navigation.
            winrt::Windows::UI::Core::SystemNavigationManager::GetForCurrentView().BackRequested(
                [](auto&&, BackRequestedEventArgs const& args) { args.Handled(true); });
        } catch (...) {
        }
        try {
            winrt::Windows::System::Display::DisplayRequest request;
            request.RequestActive();  // No screen saver while playing with the pad.
        } catch (...) {
        }

        uint32_t w = 1920, h = 1080;
        double scale = 1.0;
        size(w, h, scale);
        horizon_xbox_init_window(get_abi(window), w, h, scale);

        window.SizeChanged([this](auto&&, auto&&) {
            uint32_t w2, h2;
            double s2;
            size(w2, h2, s2);
            horizon_xbox_push_resize(w2, h2, s2);
        });
        window.Activated([](auto&&, WindowActivatedEventArgs const& args) {
            horizon_xbox_push_focus(args.WindowActivationState() != CoreWindowActivationState::Deactivated);
        });
        window.VisibilityChanged([](auto&&, VisibilityChangedEventArgs const& args) {
            horizon_xbox_push_focus(args.Visible());
        });
        window.Closed([](auto&&, auto&&) { horizon_xbox_push_close(); });

        // Initialize IME (system keyboard) on the UI thread now that we have the CoreWindow.
        ime_ensure_initialized(window);

        window.KeyDown([](auto&&, KeyEventArgs const& args) {
            auto vk = static_cast<uint32_t>(args.VirtualKey());
            // 0xC3..0xDA are the pad's own virtual keys: the pad is read through Gamepad.
            if (vk >= 0xC3 && vk <= 0xDA) return;
            horizon_xbox_push_key(vk, true, args.KeyStatus().WasKeyDown);
        });
        window.KeyUp([](auto&&, KeyEventArgs const& args) {
            auto vk = static_cast<uint32_t>(args.VirtualKey());
            if (vk >= 0xC3 && vk <= 0xDA) return;
            horizon_xbox_push_key(vk, false, false);
        });
        window.CharacterReceived([](auto&&, CharacterReceivedEventArgs const& args) {
            horizon_xbox_push_char(args.KeyCode());
        });

        window.PointerMoved([this](auto&&, PointerEventArgs const& args) {
            auto p = args.CurrentPoint().Position();
            horizon_xbox_push_pointer_move(p.X * m_scale, p.Y * m_scale);
        });
        window.PointerPressed([this](auto&&, PointerEventArgs const& args) { pointer_button(args, true); });
        window.PointerReleased([this](auto&&, PointerEventArgs const& args) { pointer_button(args, false); });
        window.PointerWheelChanged([](auto&&, PointerEventArgs const& args) {
            auto props = args.CurrentPoint().Properties();
            float delta = static_cast<float>(props.MouseWheelDelta()) / 120.0f;
            if (props.IsHorizontalMouseWheel()) {
                horizon_xbox_push_pointer_wheel(delta, 0.0f);
            } else {
                horizon_xbox_push_pointer_wheel(0.0f, delta);
            }
        });
    }

    void pointer_button(PointerEventArgs const& args, bool pressed) {
        using Kind = winrt::Windows::UI::Input::PointerUpdateKind;
        auto p = args.CurrentPoint().Position();
        horizon_xbox_push_pointer_move(p.X * m_scale, p.Y * m_scale);
        uint8_t button;
        switch (args.CurrentPoint().Properties().PointerUpdateKind()) {
            case Kind::LeftButtonPressed:
            case Kind::LeftButtonReleased: button = 0; break;
            case Kind::RightButtonPressed:
            case Kind::RightButtonReleased: button = 1; break;
            case Kind::MiddleButtonPressed:
            case Kind::MiddleButtonReleased: button = 2; break;
            case Kind::XButton1Pressed:
            case Kind::XButton1Released: button = 3; break;
            case Kind::XButton2Pressed:
            case Kind::XButton2Released: button = 4; break;
            default: return;
        }
        horizon_xbox_push_pointer_button(button, pressed);
    }

    void Load(hstring const&) {}

    void Run() {
        auto window = CoreWindow::GetForCurrentThread();
        window.Activate();
        shell_log(L"AppView::Run: view started");

        horizon_xbox_register_rumble_cb(&rumble);

        // LocalFolder is the game's home (saves, options, logs, resources the player uploaded).
        std::string home = to_utf8(winrt::Windows::Storage::ApplicationData::Current().LocalFolder().Path());
        shell_log(L"AppView::Run: LocalState = " + wide(home));
        // The game data is app content of the .msix: read straight from the install folder
        // (read-only, always allowed for the app's own package), no copying to LocalState or USB.
        std::string bundled;
        try {
            bundled = to_utf8(winrt::Windows::ApplicationModel::Package::Current().InstalledLocation().Path()) + "\\resources";
            shell_log(L"AppView::Run: bundled resources = " + wide(bundled));
        } catch (winrt::hresult_error const&) {
            // Unpackaged run (debugging): the game then looks into LocalState\resources.
        }

        m_pad = std::thread(poll_pad_forever);
        m_game = std::thread([home, bundled]() {
            init_apartment(apartment_type::multi_threaded);
            shell_log(L"game thread: horizon_xbox_main entered");
            run_game(home.c_str(), bundled.c_str());
            shell_log(L"game thread: horizon_xbox_main returned");
            g_game_done = true;
            // The game ended (quit from its menu): close the app.
            CoreApplication::Exit();
        });
        shell_log(L"AppView::Run: game thread started");

        window.Dispatcher().ProcessEvents(CoreProcessEventsOption::ProcessUntilQuit);

        horizon_xbox_push_close();
        g_running = false;
        if (m_pad.joinable()) m_pad.join();
        // The close request makes the game save and leave; give it a few seconds, then go.
        for (int i = 0; i < 100 && !g_game_done.load(); ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        }
        if (m_game.joinable()) {
            if (g_game_done.load()) m_game.join(); else m_game.detach();
        }
    }

    void Uninitialize() {}
};

    // The activatable runtime class EntryPoint="Horizon.App". Its factory is generated by the
    // build (module.g.cpp). CreateView hands the OS the one AppView that owns the game window.
    struct App : AppT<App>
    {
        App() = default;
        IFrameworkView CreateView()
        {
            return winrt::make<AppView>();
        }
    };

}  // namespace winrt::Horizon::implementation

namespace winrt::Horizon::factory_implementation {
    // The class factory the package activation (EntryPoint="Horizon.App") loads.
    struct App : AppT<App, implementation::App> {};
}

// The component projection's per-class source. It defines winrt_make_Horizon_App() (what module.g.cpp
// calls for EntryPoint="Horizon.App") and the projected winrt::Horizon::App constructor used by
// wWinMain. cppwinrt writes it with no includes of its own - it belongs at the end of the class's
// implementation file, after the class it instantiates - so it is included here instead of being
// compiled on its own (that is what cppwinrt does for XamlMetaDataProvider.g.cpp, too).
#include "App.g.cpp"

// ---------------------------------------------------------------------------------------------
// C ABI implementations for IME (called from Rust game thread)
// ---------------------------------------------------------------------------------------------
extern "C" {

bool horizon_xbox_show_ime(bool show, const char* initial_text, uint32_t max_len) {
    auto window = CoreWindow::GetForCurrentThread();
    if (!window) return false;
    std::string text = initial_text ? initial_text : "";
    if (text.size() > max_len) text.resize(max_len);
    bool shown = false;
    window.Dispatcher().RunAsync(
        CoreDispatcherPriority::Normal,
        [&shown, show, text, max_len]() { shown = ime_show_on_ui_thread(show, text, max_len); }).get();
    return shown;
}

bool horizon_xbox_ime_pending(void) {
    auto window = CoreWindow::GetForCurrentThread();
    if (!window) return false;
    bool pending = false;
    window.Dispatcher().RunAsync(
        CoreDispatcherPriority::Normal,
        [&pending]() { pending = ime_pending_on_ui_thread(); }).get();
    return pending;
}

uint32_t horizon_xbox_get_ime_result(char* out, uint32_t max_len) {
    auto window = CoreWindow::GetForCurrentThread();
    if (!window) return 0;
    uint32_t len = 0;
    window.Dispatcher().RunAsync(
        CoreDispatcherPriority::Normal,
        [out, max_len, &len]() { len = ime_get_result_on_ui_thread(out, max_len); }).get();
    return len;
}

}  // extern "C"

int __stdcall wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    // The multithreaded apartment, before anything touches CoreApplication: ICoreApplication::Run
    // (which is what CoreApplication::Run calls) needs it. In a single-threaded apartment Run fails,
    // the view never starts, and the console reports the launch as E_APPLICATION_ACTIVATION_EXEC_FAILURE
    // (0x8027025B) without saying why.
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
    shell_log(L"wWinMain: multithreaded apartment ready");
    install_vectored_handler();
    try {
        CoreApplication::Run(winrt::Horizon::App{});
    } catch (winrt::hresult_error const& error) {
        shell_log_hresult(L"wWinMain: CoreApplication::Run", error);
        return 1;
    }
    shell_log(L"wWinMain: CoreApplication::Run returned");
    return 0;
}
