"""For background work and permission-only checks. Never unlock or show a dialog."""

import ctypes


def disable_prompts():
    sec = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
    allowed = ctypes.c_ubyte(1)
    if (
        sec.SecKeychainSetUserInteractionAllowed(0)
        or sec.SecKeychainGetUserInteractionAllowed(ctypes.byref(allowed))
        or allowed.value
    ):
        raise RuntimeError("keychain_mode")
