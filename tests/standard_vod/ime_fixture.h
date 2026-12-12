// Only the disposable Windows test build defines NICO_INLINE_IME_FIXTURE.
// Substitute the IMM string source without changing the installed input method.
static bool nico_ime_fixture(NicoQueryIme *ime, WPARAM key, DWORD field) {
    WCHAR preedit[] = {0x305f, 0x3050, 0x306b, 0x307b, 0x3093};
    WCHAR committed[] = {0x30bf, 0x30b0};
    if (key == 0xe001 && field == GCS_COMPSTR)
        return ime->event(ime->window, NICO_IME_MARK, preedit, 5, 5);
    if (key == 0xe002 && field == GCS_RESULTSTR)
        return ime->event(ime->window, NICO_IME_RESULT, committed, 2, 0);
    return false;
}
