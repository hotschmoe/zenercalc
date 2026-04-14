// Win32 windowing -- manual extern declarations for user32/kernel32.
// No Windows SDK headers required; Zig links the system DLLs automatically
// when it sees extern "user32" / extern "kernel32" declarations.

// --- Types ---

pub const BOOL = c_int;
pub const UINT = c_uint;
pub const DWORD = c_ulong;
pub const WPARAM = usize;
pub const LPARAM = isize;
pub const LRESULT = isize;
pub const ATOM = u16;

pub const HWND = *opaque {};
pub const HINSTANCE = *opaque {};
pub const HMODULE = *opaque {};
pub const HICON = *opaque {};
pub const HCURSOR = *opaque {};
pub const HBRUSH = *opaque {};

pub const WNDPROC = *const fn (HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;

pub const RECT = extern struct {
    left: i32 = 0,
    top: i32 = 0,
    right: i32 = 0,
    bottom: i32 = 0,
};

pub const POINT = extern struct {
    x: i32 = 0,
    y: i32 = 0,
};

pub const MSG = extern struct {
    hwnd: ?HWND = null,
    message: UINT = 0,
    wParam: WPARAM = 0,
    lParam: LPARAM = 0,
    time: DWORD = 0,
    pt: POINT = .{},
};

pub const WNDCLASSEXW = extern struct {
    cbSize: UINT = @sizeOf(WNDCLASSEXW),
    style: UINT = 0,
    lpfnWndProc: ?WNDPROC = null,
    cbClsExtra: c_int = 0,
    cbWndExtra: c_int = 0,
    hInstance: ?HINSTANCE = null,
    hIcon: ?HICON = null,
    hCursor: ?HCURSOR = null,
    hbrBackground: ?HBRUSH = null,
    lpszMenuName: ?[*:0]const u16 = null,
    lpszClassName: ?[*:0]const u16 = null,
    hIconSm: ?HICON = null,
};

// --- Constants ---

pub const WM_DESTROY: UINT = 0x0002;
pub const WM_SIZE: UINT = 0x0005;
pub const WM_PAINT: UINT = 0x000F;
pub const WM_CLOSE: UINT = 0x0010;
pub const WM_QUIT: UINT = 0x0012;

pub const WS_OVERLAPPEDWINDOW: DWORD = 0x00CF0000;
pub const WS_VISIBLE: DWORD = 0x10000000;

pub const CS_HREDRAW: UINT = 0x0002;
pub const CS_VREDRAW: UINT = 0x0001;

pub const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));

pub const PM_REMOVE: UINT = 0x0001;
pub const SW_SHOW: c_int = 5;
pub const IDC_ARROW: usize = 32512;

// --- user32 / kernel32 imports ---

pub extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) ATOM;
pub extern "user32" fn CreateWindowExW(
    dwExStyle: DWORD,
    lpClassName: [*:0]const u16,
    lpWindowName: [*:0]const u16,
    dwStyle: DWORD,
    x: i32,
    y: i32,
    nWidth: i32,
    nHeight: i32,
    hWndParent: ?HWND,
    hMenu: ?*opaque {},
    hInstance: ?HINSTANCE,
    lpParam: ?*anyopaque,
) callconv(.winapi) ?HWND;
pub extern "user32" fn ShowWindow(HWND, c_int) callconv(.winapi) BOOL;
pub extern "user32" fn DefWindowProcW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
pub extern "user32" fn PeekMessageW(*MSG, ?HWND, UINT, UINT, UINT) callconv(.winapi) BOOL;
pub extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) BOOL;
pub extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
pub extern "user32" fn PostQuitMessage(c_int) callconv(.winapi) void;
pub extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) BOOL;
pub extern "user32" fn LoadCursorW(?HINSTANCE, usize) callconv(.winapi) ?HCURSOR;
pub extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?HMODULE;

// --- Window helper ---

pub const Window = struct {
    hwnd: HWND,
    hinstance: HINSTANCE,
    width: u32,
    height: u32,

    pub fn create(width: i32, height: i32, title: [*:0]const u16, wndproc: WNDPROC) !Window {
        const hinstance: HINSTANCE = @ptrCast(GetModuleHandleW(null) orelse
            return error.NoModuleHandle);

        const class_name: [*:0]const u16 = &[_:0]u16{ 'Z', 'e', 'n', 'e', 'r', 'U', 'I' };

        const wc = WNDCLASSEXW{
            .style = CS_HREDRAW | CS_VREDRAW,
            .lpfnWndProc = wndproc,
            .hInstance = hinstance,
            .hCursor = LoadCursorW(null, IDC_ARROW),
            .lpszClassName = class_name,
        };
        if (RegisterClassExW(&wc) == 0) return error.RegisterClassFailed;

        const hwnd = CreateWindowExW(
            0,
            class_name,
            title,
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            width,
            height,
            null,
            null,
            hinstance,
            null,
        ) orelse return error.CreateWindowFailed;

        var rect: RECT = .{};
        _ = GetClientRect(hwnd, &rect);

        return .{
            .hwnd = hwnd,
            .hinstance = hinstance,
            .width = @intCast(rect.right - rect.left),
            .height = @intCast(rect.bottom - rect.top),
        };
    }

    pub fn processMessages(self: *Window) bool {
        var msg: MSG = .{};
        while (PeekMessageW(&msg, null, 0, 0, PM_REMOVE) != 0) {
            if (msg.message == WM_QUIT) return false;
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }

        var rect: RECT = .{};
        _ = GetClientRect(self.hwnd, &rect);
        self.width = @intCast(rect.right - rect.left);
        self.height = @intCast(rect.bottom - rect.top);
        return true;
    }
};
