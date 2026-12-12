// Included only in the disposable hosted visitor build. Test the same HWND,
// focused vlang/gui layout and character position response used by Windows.
static bool nico_check_query_position(HWND hwnd, int last) {
    IMECHARPOSITION a = {.dwSize = sizeof a}, b = {.dwSize = sizeof b, .dwCharPos = last};
    if (!SendMessageW(hwnd, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&a) ||
        !SendMessageW(hwnd, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&b) ||
        !PtInRect(&a.rcDocument, a.pt) || !PtInRect(&b.rcDocument, b.pt) ||
        !a.cLineHeight || a.pt.x >= b.pt.x || a.pt.y != b.pt.y) return false;

    // Exercise synthetic logical-to-client ratios. Do not change desktop DPI.
    RECT client;
    if (!GetClientRect(hwnd, &client)) return false;
    for (int scale = 2; scale <= 4; ++scale) {
        NicoImeBounds test = {.hwnd = hwnd};
        if (!nico_ime_bounds(&test, 40, 30, 16, MulDiv(client.right, 2, scale),
                             MulDiv(client.bottom, 2, scale), 14, 12, 180, 50) ||
            test.caret.left != 20 * scale || test.caret.top != 15 * scale ||
            test.caret.bottom != 23 * scale) return false;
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
    if (key == 0xe004 && field == GCS_RESULTSTR)
        return nico_check_query_position(hwnd, 9) &&
               ime->event(ime->window, NICO_IME_RESULT, committed, 4, 0);
    return false;
}
