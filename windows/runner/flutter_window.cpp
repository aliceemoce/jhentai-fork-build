#include "flutter_window.h"

#include <atomic>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Reader pages have no text fields, but Flutter's Windows text input stack
// (IME/TSF) keeps swallowing Shift+Space (full/half-width toggle) before the
// key event reaches Dart. Catch it with a low-level keyboard hook and forward
// it to the active reader.
constexpr UINT kReaderShiftSpaceMessage = WM_APP + 0x3D1;

std::atomic<bool> g_reader_native_key_enabled{false};
HWND g_root_window = nullptr;
HHOOK g_keyboard_hook = nullptr;

LRESULT CALLBACK ReaderKeyboardHookProc(int code, WPARAM wparam,
                                        LPARAM lparam) {
  if (code == HC_ACTION &&
      (wparam == WM_KEYDOWN || wparam == WM_SYSKEYDOWN)) {
    const auto* key = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
    if (key->vkCode == VK_SPACE && g_reader_native_key_enabled.load() &&
        g_root_window != nullptr &&
        GetForegroundWindow() == g_root_window) {
      const bool shift_down =
          ((GetAsyncKeyState(VK_LSHIFT) | GetAsyncKeyState(VK_RSHIFT)) &
           0x8000) != 0;
      const bool other_modifier_down =
          ((GetAsyncKeyState(VK_CONTROL) | GetAsyncKeyState(VK_MENU) |
            GetAsyncKeyState(VK_LWIN) | GetAsyncKeyState(VK_RWIN)) &
           0x8000) != 0;
      if (shift_down && !other_modifier_down) {
        PostMessageW(g_root_window, kReaderShiftSpaceMessage, 0, 0);
        return 1;
      }
    }
  }
  return CallNextHookEx(g_keyboard_hook, code, wparam, lparam);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  native_key_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "jhentai/native_key",
          &flutter::StandardMethodCodec::GetInstance());
  native_key_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "setReaderActive") {
          bool enabled = false;
          if (const auto* arguments = call.arguments()) {
            if (const auto* value = std::get_if<bool>(arguments)) {
              enabled = *value;
            }
          }
          g_reader_native_key_enabled.store(enabled);
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  g_root_window = GetHandle();
  g_keyboard_hook = SetWindowsHookExW(WH_KEYBOARD_LL,
                                      ReaderKeyboardHookProc,
                                      GetModuleHandleW(nullptr), 0);

  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  return true;
}

void FlutterWindow::OnDestroy() {
  if (g_keyboard_hook != nullptr) {
    UnhookWindowsHookEx(g_keyboard_hook);
    g_keyboard_hook = nullptr;
  }
  g_root_window = nullptr;
  g_reader_native_key_enabled.store(false);

  native_key_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kReaderShiftSpaceMessage) {
    if (native_key_channel_) {
      native_key_channel_->InvokeMethod("shiftSpace", nullptr);
    }
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}