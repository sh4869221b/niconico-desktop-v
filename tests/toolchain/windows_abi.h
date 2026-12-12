#include <windows.h>
#include <dwmapi.h>
#include <stdint.h>
#include <string.h>
#ifndef SOKOL_GFX_INCLUDED
#include <sokol_gfx.h>
#endif

_Static_assert(sizeof(((sg_range *)0)->size) == sizeof(void *), "sg_range.size width");
_Static_assert(sizeof(WPARAM) == sizeof(void *) && (WPARAM)-1 > (WPARAM)0, "WPARAM width and sign");
_Static_assert(sizeof(LPARAM) == sizeof(void *) && (LPARAM)-1 < (LPARAM)0, "LPARAM width and sign");
_Static_assert(sizeof(LRESULT) == sizeof(void *) && (LRESULT)-1 < (LRESULT)0, "LRESULT width and sign");

typedef LRESULT (WINAPI *nico_send_message_abi)(HWND, UINT, WPARAM, LPARAM);
_Static_assert(__builtin_types_compatible_p(__typeof__(&SendMessageW), nico_send_message_abi),
               "SendMessageW SDK signature");
typedef HRESULT (WINAPI *nico_dwm_attr_abi)(HWND, DWORD, LPCVOID, DWORD);
_Static_assert(__builtin_types_compatible_p(__typeof__(&DwmSetWindowAttribute), nico_dwm_attr_abi),
               "DwmSetWindowAttribute SDK signature");
_Static_assert(sizeof(BOOL) == sizeof(int32_t), "Win32 title bar BOOL width");

static inline BOOL nico_abi_dark_flag(const void *data, DWORD length) {
    BOOL flag = -1;
    if (length == sizeof(flag)) memcpy(&flag, data, sizeof(flag));
    return flag;
}

static inline size_t nico_abi_range_size(const sg_range *range) {
    return range->size;
}

static inline LRESULT WINAPI nico_abi_message(HWND window, UINT message, WPARAM word, LPARAM data) {
    if (window != NULL || message != WM_APP || word != (WPARAM)0x98765432abcdef01ULL) {
        return 0;
    }
    if (data != -(LPARAM)0x12345678abcdef01LL) {
        return 0;
    }
    return -(LRESULT)0x23456789abcdef01LL;
}
