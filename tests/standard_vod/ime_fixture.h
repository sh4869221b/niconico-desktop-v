// Included only in the disposable hosted visitor build. Test the same HWND,
// focused vlang/gui layout and character position response used by Windows.
static bool nico_check_query_position(HWND hwnd, int last) {
    IMECHARPOSITION a = {.dwSize = sizeof a}, b = {.dwSize = sizeof b, .dwCharPos = last};
    if (!SendMessageW(hwnd, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&a) ||
        !SendMessageW(hwnd, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&b) ||
        !PtInRect(&a.rcDocument, a.pt) || !PtInRect(&b.rcDocument, b.pt) ||
        !a.cLineHeight || a.pt.x >= b.pt.x || a.pt.y != b.pt.y) return false;

    // Compare the field's actual rendered caret in client coordinates with
    // the character location in screen pixels. This catches extra scaling
    // or a second window-origin translation in the off-origin case.
    NicoQueryIme *ime = nico_query_ime(hwnd);
    NicoImeBounds current = {.hwnd = hwnd};
    POINT origin = {0};
    if (!ime || !ime->locate(ime->window, -1, &current) ||
        !ClientToScreen(hwnd, &origin)) return false;
    IMECHARPOSITION cursor = {.dwSize = sizeof cursor, .dwCharPos = last == 9 ? 3 : last};
    if (!SendMessageW(hwnd, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&cursor) ||
        cursor.pt.x != current.caret.left + origin.x ||
        cursor.pt.y != current.caret.top + origin.y ||
        cursor.cLineHeight != (DWORD)(current.caret.bottom - current.caret.top)) return false;
    OffsetRect(&current.field, origin.x, origin.y);
    if (!EqualRect(&current.field, &cursor.rcDocument)) return false;
    // Exercise synthetic logical-to-client ratios. Do not change desktop DPI.
    RECT client;
    if (!GetClientRect(hwnd, &client)) return false;
    for (int scale = 4; scale <= 8; ++scale) {
        NicoImeBounds test = {.hwnd = hwnd};
        if (!nico_ime_bounds(&test, 40, 32, 16, MulDiv(client.right, 4, scale),
                             MulDiv(client.bottom, 4, scale), 14, 12, 180, 50) ||
            test.caret.left != 10 * scale || test.caret.top != 8 * scale ||
            test.caret.bottom != 12 * scale) return false;
    }
    return true;
}

static bool nico_ime_fixture(HWND hwnd, NicoQueryIme *ime, WPARAM key, DWORD field) {
    WCHAR preedit[] = {0x305f, 0x3050, 0x306b, 0x307b, 0x3093};
    WCHAR extended[] = {0x3054, 0x3046, 0x305b, 0x3044, 0x305f, 0x3050, 0x306b, 0x307b, 0x3093};
    WCHAR committed[] = {0x5408, 0x6210, 0x30bf, 0x30b0};
    if (key == 0xe001 && field == GCS_COMPSTR)
        return ime->event(ime->window, NICO_IME_MARK, preedit, 5, 5);
    if (key == 0xe003 && field == GCS_COMPSTR)
        return ime->event(ime->window, NICO_IME_MARK, extended, 9, 3);
    if (key == 0xe002 && field == GCS_RESULTSTR)
        return nico_check_query_position(hwnd, 5) &&
               ime->event(ime->window, NICO_IME_RESULT, committed + 2, 2, 0);
    if (key == 0xe003 && field == GCS_RESULTSTR) {
        // The caret follows two Japanese characters and precedes the suffix.
        IMECHARPOSITION start = {.dwSize = sizeof start};
        if (!SendMessageW(hwnd, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&start) ||
            start.rcDocument.left < 70 || start.rcDocument.top < 50 ||
            start.pt.x - start.rcDocument.left < 24) return false;
        return nico_check_query_position(hwnd, 5) &&
               ime->event(ime->window, NICO_IME_RESULT, committed + 2, 1, 0);
    }
    if (key == 0xe004 && field == GCS_RESULTSTR)
        return nico_check_query_position(hwnd, 9) &&
               ime->event(ime->window, NICO_IME_RESULT, committed, 4, 0);
    return false;
}
