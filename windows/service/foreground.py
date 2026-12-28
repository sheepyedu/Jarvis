"""Opt-in app duration sampling. Never read titles, keystrokes or window text."""

import ctypes
import json
import time
from ctypes import wintypes
from pathlib import PureWindowsPath

user = ctypes.WinDLL("user32", use_last_error=True)
kernel = ctypes.WinDLL("kernel32", use_last_error=True)
user.GetForegroundWindow.restype = wintypes.HWND
user.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
kernel.OpenProcess.restype = wintypes.HANDLE
kernel.CloseHandle.argtypes = [wintypes.HANDLE]
kernel.QueryFullProcessImageNameW.argtypes = [
    wintypes.HANDLE,
    wintypes.DWORD,
    wintypes.LPWSTR,
    ctypes.POINTER(wintypes.DWORD),
]


def current():
    window = user.GetForegroundWindow()
    if not window:
        return
    pid = wintypes.DWORD()
    user.GetWindowThreadProcessId(window, ctypes.byref(pid))
    proc = kernel.OpenProcess(0x1000, False, pid.value)
    if not proc:
        return
    try:
        size = wintypes.DWORD(32768)
        name = ctypes.create_unicode_buffer(size.value)
        if kernel.QueryFullProcessImageNameW(proc, 0, name, ctypes.byref(size)):
            app = PureWindowsPath(name.value).stem
            if app.lower() not in ("lockapp", "logonui"):
                return app
    finally:
        kernel.CloseHandle(proc)


if __name__ == "__main__":
    last = None
    start = prev = time.time()
    while True:
        now = time.time()
        name = current()
        if last != name or now - start >= 60 or now - prev > 10:
            stop = prev if now - prev > 10 else now
            if last and stop - start >= 1:
                print(
                    json.dumps(
                        {
                            "app": last,
                            "when": int(start * 1000),
                            "duration": int(stop - start),
                        }
                    ),
                    flush=True,
                )
            start = now
        prev, last = now, name
        time.sleep(2)
