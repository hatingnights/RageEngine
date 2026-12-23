"""Shared by the live tests: talking to the running server (current protocol, with its headers) and
pressing buttons in the windows of one process (Win32 messages; nothing moves the mouse)."""
import ctypes
import http.client
import json
import os
import struct
import sys
import time
import urllib.parse
import zlib
from ctypes import wintypes as wt

VERSION = '2026-07-28'
FAILS = []
PREFIX = ''    # put before every check name, to tell two runs of the same checks apart


def check(name, condition, extra=''):
    name = PREFIX + name
    if condition:
        print('ok   ' + name, flush=True)
    else:
        FAILS.append(name)
        print('FAIL ' + name + (' ' + str(extra)[:600] if extra != '' else ''), flush=True)
    return bool(condition)


def finish():
    print('%d FAILED' % len(FAILS) if FAILS else 'ALL PASS', flush=True)
    sys.exit(1 if FAILS else 0)


def wait_until(condition, seconds=10.0, step=0.1):
    end = time.monotonic() + seconds
    while True:
        value = condition()
        if value:
            return value
        if time.monotonic() > end:
            return value
        time.sleep(step)


# ---- protocol --------------------------------------------------------------------------------------

class Server:
    def __init__(self, session_file):
        self.session_file = session_file
        self.reload()
        self.next_id = 0

    def reload(self):
        with open(self.session_file, encoding='utf-8-sig') as handle:
            session = json.load(handle)
        self.url = session['url']
        self.token = session['token']
        self.port = urllib.parse.urlsplit(self.url).port

    def raw(self, body, headers=None, method='POST', token=True, timeout=60):
        connection = http.client.HTTPConnection('127.0.0.1', self.port, timeout=timeout)
        try:
            all_headers = {'Content-Type': 'application/json', 'Accept': 'application/json, text/event-stream'}
            if token:
                all_headers['Authorization'] = 'Bearer ' + self.token
            all_headers.update(headers or {})
            connection.request(method, '/mcp', body, all_headers)
            response = connection.getresponse()
            data = response.read()
            return response.status, data
        finally:
            connection.close()

    def rpc(self, method, params=None):
        self.next_id += 1
        params = dict(params or {})
        params['_meta'] = {'io.modelcontextprotocol/protocolVersion': VERSION,
                           'io.modelcontextprotocol/clientCapabilities': {},
                           'io.modelcontextprotocol/clientInfo': {'name': 'runtime-test', 'version': '1'}}
        headers = {'MCP-Protocol-Version': VERSION, 'Mcp-Method': method}
        if method in ('tools/call', 'prompts/get'):
            headers['Mcp-Name'] = params['name']
        if method == 'resources/read':
            headers['Mcp-Name'] = params['uri']
        status, data = self.raw(json.dumps({'jsonrpc': '2.0', 'id': self.next_id, 'method': method,
                                            'params': params}), headers)
        reply = json.loads(data)
        reply['_status'] = status
        return reply

    def call(self, tool, arguments=None):
        """(data, None) or (None, {code, message, hint})."""
        reply = self.rpc('tools/call', {'name': tool, 'arguments': arguments or {}})
        if 'error' in reply:
            return None, {'code': 'rpc %s' % reply['error']['code'], 'message': reply['error']['message']}
        result = reply['result']
        if result.get('isError'):
            return None, result.get('structuredContent') or {'code': '?', 'message': result}
        return result['structuredContent'], None

    def ok(self, name, tool, arguments=None):
        """The tool must succeed; returns its data ({} when it did not)."""
        data, error = self.call(tool, arguments)
        check(name, error is None, error)
        return data or {}

    def refused(self, name, tool, arguments, code):
        data, error = self.call(tool, arguments)
        check(name, error is not None and error.get('code') == code, error or data)
        return error or {}

    def job(self, data, seconds=60):
        """Follows a scan that is still running to its result."""
        end = time.monotonic() + seconds
        while data.get('state') == 'running' and time.monotonic() < end:
            state, error = self.call('get_job', {'job_id': data['job_id'], 'wait_ms': 10000})
            if error:
                return {'error': error}
            if state.get('state') == 'done':
                return state.get('result', {})
            if state.get('state') != 'running':
                return state
        return data


# ---- windows ---------------------------------------------------------------------------------------

user32 = ctypes.WinDLL('user32', use_last_error=True)
ENUM = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
user32.EnumWindows.argtypes = [ENUM, wt.LPARAM]
user32.EnumChildWindows.argtypes = [wt.HWND, ENUM, wt.LPARAM]
user32.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.POINTER(wt.DWORD)]
user32.IsWindowVisible.argtypes = [wt.HWND]
user32.IsWindowEnabled.argtypes = [wt.HWND]
user32.GetForegroundWindow.restype = wt.HWND
user32.PostMessageW.argtypes = [wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM]
user32.SendMessageTimeoutW.argtypes = [wt.HWND, wt.UINT, wt.WPARAM, ctypes.c_void_p, wt.UINT, wt.UINT,
                                       ctypes.POINTER(ctypes.c_size_t)]
user32.GetClassNameW.argtypes = [wt.HWND, wt.LPWSTR, ctypes.c_int]
user32.GetMenu.argtypes = [wt.HWND]
user32.GetMenu.restype = wt.HMENU
user32.GetSubMenu.argtypes = [wt.HMENU, ctypes.c_int]
user32.GetSubMenu.restype = wt.HMENU
user32.GetMenuItemCount.argtypes = [wt.HMENU]
user32.GetMenuItemID.argtypes = [wt.HMENU, ctypes.c_int]
user32.GetMenuItemID.restype = wt.UINT
user32.GetMenuStringW.argtypes = [wt.HMENU, wt.UINT, wt.LPWSTR, ctypes.c_int, wt.UINT]
user32.GetMenuState.argtypes = [wt.HMENU, wt.UINT, wt.UINT]
user32.GetMenuState.restype = wt.UINT


def send(window, message, wparam=0, lparam=None, timeout=5000):
    result = ctypes.c_size_t(0)
    ok = user32.SendMessageTimeoutW(window, message, wparam, lparam, 2, timeout, ctypes.byref(result))
    return result.value if ok else None


def text_of(window):
    buffer = ctypes.create_unicode_buffer(1024)
    send(window, 0x0D, 1024, ctypes.cast(buffer, ctypes.c_void_p))      # WM_GETTEXT
    return buffer.value


def class_of(window):
    buffer = ctypes.create_unicode_buffer(256)
    user32.GetClassNameW(window, buffer, 256)
    return buffer.value


def top_windows(pid):
    found = []

    def see(window, _):
        owner = wt.DWORD()
        user32.GetWindowThreadProcessId(window, ctypes.byref(owner))
        if owner.value == pid and user32.IsWindowVisible(window):
            found.append(window)
        return True

    user32.EnumWindows(ENUM(see), 0)
    return found


def find_window(pid, title, seconds=10.0):
    return wait_until(lambda: next((w for w in top_windows(pid) if text_of(w) == title), None), seconds)


def children(window):
    found = []
    if not window:        # EnumChildWindows(NULL) would walk the windows of every program
        return found

    def see(child, _):
        found.append(child)
        return True

    user32.EnumChildWindows(window, ENUM(see), 0)
    return found


def child(window, prefix, seconds=5.0):
    """The child whose text starts with prefix (ignoring the & of an accelerator)."""
    return wait_until(lambda: next((c for c in children(window)
                                    if text_of(c).replace('&', '').startswith(prefix)), None), seconds)


def click(window):
    user32.PostMessageW(window, 0xF5, 0, 0)          # BM_CLICK


def press_button(button):
    """Tells the form that the button was pressed, as the button itself does on a click. Unlike
    BM_CLICK it does not need the window to be active, so it neither takes the focus from whatever
    the person at the desktop is doing nor depends on it. A disabled button is not pressed."""
    if not enabled(button):
        return False
    parent = user32.GetParent(button)
    identifier = user32.GetDlgCtrlID(button) & 0xFFFF
    user32.PostMessageW(parent, 0x111, identifier, button)        # WM_COMMAND, BN_CLICKED
    return True


def tick_box(box):
    """Ticks a check box the same way. The program's check boxes toggle themselves when told that
    they were clicked, so nothing else is set."""
    if send(box, 0xF0) != 1:                                       # BM_GETCHECK
        press_button(box)


def enabled(window):
    return bool(user32.IsWindowEnabled(window))


def close(window):
    user32.PostMessageW(window, 0x10, 0, 0)          # WM_CLOSE


def menu_item(main_window, menu_name, prefix):
    """(command id, enabled) of an item of a top level menu."""
    menu = user32.GetMenu(main_window)
    for i in range(user32.GetMenuItemCount(menu)):
        buffer = ctypes.create_unicode_buffer(128)
        user32.GetMenuStringW(menu, i, buffer, 128, 0x400)
        if buffer.value.replace('&', '') != menu_name:
            continue
        sub = user32.GetSubMenu(menu, i)
        for j in range(user32.GetMenuItemCount(sub)):
            item = ctypes.create_unicode_buffer(128)
            user32.GetMenuStringW(sub, j, item, 128, 0x400)
            if item.value.replace('&', '').startswith(prefix):
                state = user32.GetMenuState(sub, j, 0x400)
                return user32.GetMenuItemID(sub, j), not state & 3
    return None, False


def invoke_menu(main_window, menu_name, prefix, seconds=5.0):
    def ready():
        command, on = menu_item(main_window, menu_name, prefix)
        return command if on else None

    command = wait_until(ready, seconds)
    if command is None:
        return False
    user32.PostMessageW(main_window, 0x111, command, 0)          # WM_COMMAND
    return True


def main_window(pid):
    return wait_until(lambda: next((w for w in top_windows(pid) if user32.GetMenu(w)), None), 10)


# ---- keys and the status bar ------------------------------------------------------------------------

kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
kernel32.OpenProcess.restype = wt.HANDLE
kernel32.VirtualAllocEx.restype = ctypes.c_void_p
kernel32.VirtualAllocEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_size_t, wt.DWORD, wt.DWORD]
kernel32.VirtualFreeEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_size_t, wt.DWORD]
kernel32.ReadProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                                       ctypes.POINTER(ctypes.c_size_t)]
kernel32.CloseHandle.argtypes = [wt.HANDLE]
user32.GetWindowRect.argtypes = [wt.HWND, ctypes.POINTER(wt.RECT)]
user32.GetClientRect.argtypes = [wt.HWND, ctypes.POINTER(wt.RECT)]
user32.GetParent.argtypes = [wt.HWND]
user32.GetParent.restype = wt.HWND
user32.GetDlgCtrlID.argtypes = [wt.HWND]
user32.AttachThreadInput.argtypes = [wt.DWORD, wt.DWORD, wt.BOOL]


def width_of(window):
    rect = wt.RECT()
    user32.GetWindowRect(window, ctypes.byref(rect))
    return rect.right - rect.left


def key(control, code):
    """A key for a control, whatever the person at the desktop is doing (as [RageWin]::Press)."""
    other = user32.GetWindowThreadProcessId(control, None)
    mine = kernel32.GetCurrentThreadId()
    attached = user32.AttachThreadInput(mine, other, True)
    if attached:
        user32.SetKeyboardState((ctypes.c_ubyte * 256)())
    send(control, 0x100, code, 1)
    send(control, 0x101, code, 0xC0000001)
    if attached:
        user32.AttachThreadInput(mine, other, False)


def status_bar(window):
    return next((c for c in children(window) if 'statusbar' in class_of(c).lower()), None)


def status_parts(window, pid):
    """(left, right) of each panel of the status bar; reads the control's own memory. The texts are
    not in the control: the themed bar draws them from the program's data."""
    bar = status_bar(window)
    process = kernel32.OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, False, pid)
    remote = kernel32.VirtualAllocEx(process, None, 4096, 0x3000, 0x04)
    try:
        count = send(bar, 0x406, 0, 0) or 0                            # SB_GETPARTS
        send(bar, 0x406, count, remote)
        edges = (ctypes.c_int * count)()
        got = ctypes.c_size_t()
        kernel32.ReadProcessMemory(process, remote, edges, ctypes.sizeof(edges), ctypes.byref(got))
        client = wt.RECT()
        user32.GetClientRect(bar, ctypes.byref(client))
        parts, left = [], 0
        for i in range(count):
            right = edges[i] if edges[i] >= 0 else client.right
            parts.append((left, right))
            left = right
        return parts
    finally:
        kernel32.VirtualFreeEx(process, remote, 0, 0x8000)
        kernel32.CloseHandle(process)


# ---- pictures of the application's own windows ------------------------------------------------------

gdi32 = ctypes.WinDLL('gdi32')
user32.GetDC.restype = wt.HDC
user32.GetDC.argtypes = [wt.HWND]
user32.ReleaseDC.argtypes = [wt.HWND, wt.HDC]
user32.PrintWindow.argtypes = [wt.HWND, wt.HDC, wt.UINT]
gdi32.CreateCompatibleDC.restype = wt.HDC
gdi32.CreateCompatibleDC.argtypes = [wt.HDC]
gdi32.CreateCompatibleBitmap.restype = wt.HBITMAP
gdi32.CreateCompatibleBitmap.argtypes = [wt.HDC, ctypes.c_int, ctypes.c_int]
gdi32.SelectObject.restype = wt.HGDIOBJ
gdi32.SelectObject.argtypes = [wt.HDC, wt.HGDIOBJ]
gdi32.GetDIBits.argtypes = [wt.HDC, wt.HBITMAP, wt.UINT, wt.UINT, ctypes.c_void_p, ctypes.c_void_p, wt.UINT]
gdi32.DeleteObject.argtypes = [wt.HGDIOBJ]
gdi32.DeleteDC.argtypes = [wt.HDC]
user32.SetProcessDPIAware()


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [('biSize', wt.DWORD), ('biWidth', wt.LONG), ('biHeight', wt.LONG), ('biPlanes', wt.WORD),
                ('biBitCount', wt.WORD), ('biCompression', wt.DWORD), ('biSizeImage', wt.DWORD),
                ('biXPelsPerMeter', wt.LONG), ('biYPelsPerMeter', wt.LONG), ('biClrUsed', wt.DWORD),
                ('biClrImportant', wt.DWORD)]


def capture(window):
    """(width, height, BGRA bytes, top row first) of one window, whatever covers it."""
    rect = wt.RECT()
    user32.GetWindowRect(window, ctypes.byref(rect))
    width, height = rect.right - rect.left, rect.bottom - rect.top
    screen = user32.GetDC(None)
    memory = gdi32.CreateCompatibleDC(screen)
    bitmap = gdi32.CreateCompatibleBitmap(screen, width, height)
    old = gdi32.SelectObject(memory, bitmap)
    user32.PrintWindow(window, memory, 2)
    gdi32.SelectObject(memory, old)
    header = BITMAPINFOHEADER(ctypes.sizeof(BITMAPINFOHEADER), width, -height, 1, 32, 0, 0, 0, 0, 0, 0)
    pixels = ctypes.create_string_buffer(width * height * 4)
    gdi32.GetDIBits(memory, bitmap, 0, height, pixels, ctypes.byref(header), 0)
    gdi32.DeleteObject(bitmap)
    gdi32.DeleteDC(memory)
    user32.ReleaseDC(None, screen)
    return width, height, pixels.raw


def save_picture(window, name):
    """A PNG of the window in RAGEENGINE_SHOTS, when that is set."""
    folder = os.environ.get('RAGEENGINE_SHOTS')
    if not folder:
        return
    width, height, pixels = capture(window)
    rows = bytearray()
    for y in range(height):
        row = bytearray(pixels[y * width * 4:(y + 1) * width * 4])
        row[0::4], row[2::4] = row[2::4], row[0::4]            # BGRA to RGBA
        row[3::4] = b'\xff' * width
        rows += b'\x00' + row

    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))

    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, name + '.png'), 'wb') as handle:
        handle.write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0))
                     + chunk(b'IDAT', zlib.compress(bytes(rows))) + chunk(b'IEND', b''))


def accented(window, pid, panel):
    """True when the status bar panel shows text in the theme's accent colour (orange)."""
    bar = status_bar(window)
    left, right = status_parts(window, pid)[panel]
    whole, part = wt.RECT(), wt.RECT()
    user32.GetWindowRect(window, ctypes.byref(whole))
    user32.GetWindowRect(bar, ctypes.byref(part))
    width, height, pixels = capture(window)
    found = 0
    for y in range(max(0, part.top - whole.top), min(height, part.bottom - whole.top)):
        for x in range(part.left - whole.left + left, min(width, part.left - whole.left + right)):
            blue, green, red = pixels[y * width * 4 + x * 4:y * width * 4 + x * 4 + 3]
            if red > 170 and 50 < green < 170 and blue < 70:
                found += 1
    return found > 20


def click_status(window, pid, panel):
    bar = status_bar(window)
    left, right = status_parts(window, pid)[panel]
    rect = wt.RECT()
    user32.GetClientRect(bar, ctypes.byref(rect))
    point = ((left + min(20, (right - left) // 2)) & 0xFFFF) | ((rect.bottom // 2) << 16)
    user32.PostMessageW(bar, 0x201, 1, point)
    user32.PostMessageW(bar, 0x202, 0, point)


# ---- activation -------------------------------------------------------------------------------------

class GUITHREADINFO(ctypes.Structure):
    _fields_ = [('cbSize', wt.DWORD), ('flags', wt.DWORD), ('hwndActive', wt.HWND), ('hwndFocus', wt.HWND),
                ('hwndCapture', wt.HWND), ('hwndMenuOwner', wt.HWND), ('hwndMoveSize', wt.HWND),
                ('hwndCaret', wt.HWND), ('rcCaret', wt.RECT)]


user32.GetGUIThreadInfo.argtypes = [wt.DWORD, ctypes.POINTER(GUITHREADINFO)]
user32.SetActiveWindow.argtypes = [wt.HWND]
user32.SetActiveWindow.restype = wt.HWND
user32.IsWindow.argtypes = [wt.HWND]


def activate(window):
    """Makes a window the active one of its program, as a click on it would."""
    other = user32.GetWindowThreadProcessId(window, None)
    mine = kernel32.GetCurrentThreadId()
    attached = user32.AttachThreadInput(mine, other, True)
    user32.SetActiveWindow(window)
    if attached:
        user32.AttachThreadInput(mine, other, False)


def active_window(window):
    """The active window of the thread that owns window."""
    info = GUITHREADINFO(cbSize=ctypes.sizeof(GUITHREADINFO))
    user32.GetGUIThreadInfo(user32.GetWindowThreadProcessId(window, None), ctypes.byref(info))
    return info.hwndActive


def pointer_over(window):
    """True when the mouse pointer is on the window: a person may have clicked it."""
    rect, point = wt.RECT(), wt.POINT()
    user32.GetWindowRect(window, ctypes.byref(rect))
    user32.GetCursorPos(ctypes.byref(point))
    return rect.left <= point.x < rect.right and rect.top <= point.y < rect.bottom


def read_json(path, seconds=5.0):
    """A file another process rewrites: retries while it is half written."""
    def attempt():
        try:
            with open(path, encoding='utf-8') as handle:
                return json.load(handle)
        except (OSError, ValueError):
            return None

    value = wait_until(attempt, seconds, 0.03)
    if value is None:
        raise OSError('cannot read ' + os.path.basename(path))
    return value
