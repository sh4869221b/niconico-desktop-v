#ifndef NICO_GUI_QUERY_IME_H
#define NICO_GUI_QUERY_IME_H

#include <stdbool.h>
#include <stdlib.h>
#include <windows.h>
#include <commctrl.h>
#include <imm.h>

// Per catalog HWND, on the Sokol window thread. The GUI window owns the
// callback target for the lifetime of the native window.
typedef bool (*NicoImeEvent)(void *, int, unsigned short *, int, int);
typedef bool (*NicoImeLocate)(void *, int, void *);
enum { NICO_IME_TARGET, NICO_IME_MARK, NICO_IME_RESULT, NICO_IME_CLEAR, NICO_IME_PLACE };
typedef struct {
    void *window;
    NicoImeEvent event;
    NicoImeLocate locate;
    bool active, result;
    RECT caret;
} NicoQueryIme;

static LRESULT CALLBACK nico_query_subclass(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);

// GetWindowSubclass requires a comctl32 v6 manifest. Keep the catalog's
// window-local state accessible on the default Windows activation context.
static const WCHAR nico_ime_property[] = L"NicoDesktopV.QueryIME";
static NicoQueryIme *nico_query_ime(HWND hwnd) {
    return (NicoQueryIme *)GetPropW(hwnd, nico_ime_property);
}

static bool nico_ime_attach(HWND hwnd, void *window, NicoImeEvent event, NicoImeLocate locate) {
    if (!hwnd || nico_query_ime(hwnd)) return false;
    NicoQueryIme *ime = (NicoQueryIme *)calloc(1, sizeof *ime);
    if (!ime) return false;
    ime->window = window;
    ime->event = event;
    ime->locate = locate;
    if (SetPropW(hwnd, nico_ime_property, (HANDLE)ime)) {
        if (SetWindowSubclass(hwnd, nico_query_subclass, 1, (DWORD_PTR)ime)) return true;
        RemovePropW(hwnd, nico_ime_property);
    }
    free(ime);
    return false;
}

// Convert the GUI's scrolled logical caret into the HWND's actual client space.
// Use the current dimensions so a DPI or monitor change needs no fixed scale.
typedef struct { HWND hwnd; RECT caret, field; } NicoImeBounds;

static bool nico_ime_bounds(NicoImeBounds *b, int x, int y, int line, int width, int height,
                            int fx, int fy, int fw, int fh) {
    RECT area;
    if (width <= 0 || height <= 0 || line <= 0 || fw <= 0 || fh <= 0 ||
        !GetClientRect(b->hwnd, &area) || area.right <= 0 || area.bottom <= 0) return false;
    SetRect(&b->field, MulDiv(fx, area.right, width), MulDiv(fy, area.bottom, height),
            MulDiv(fx + fw, area.right, width), MulDiv(fy + fh, area.bottom, height));
    if (!IntersectRect(&b->field, &area, &b->field)) return false;
    int left = MulDiv(x, area.right, width), top = MulDiv(y, area.bottom, height);
    if (left < b->field.left) left = b->field.left;
    if (left >= b->field.right) left = b->field.right - 1;
    SetRect(&b->caret, left, top, left + 1, MulDiv(y + line, area.bottom, height));
    return IntersectRect(&b->caret, &b->caret, &b->field) != 0;
}

// IMR_QUERYCHARPOSITION uses composition-relative UTF-16 offsets and screen
// coordinates. ImmSetCandidateWindow instead expects client coordinates.
static bool nico_ime_query(HWND hwnd, NicoQueryIme *ime, IMECHARPOSITION *pos) {
    NicoImeBounds b = {.hwnd = hwnd};
    POINT origin = {0};
    if (!pos || pos->dwSize < sizeof *pos || pos->dwCharPos > 65536 ||
        !ime->locate(ime->window, (int)pos->dwCharPos, &b) || !ClientToScreen(hwnd, &origin))
        return false;
    pos->pt.x = origin.x + b.caret.left;
    pos->pt.y = origin.y + b.caret.top;
    pos->cLineHeight = b.caret.bottom - b.caret.top;
    pos->rcDocument = b.field;
    OffsetRect(&pos->rcDocument, origin.x, origin.y);
    return true;
}

static void nico_ime_position(HWND hwnd) {
    NicoQueryIme *ime = nico_query_ime(hwnd);
    NicoImeBounds b = {.hwnd = hwnd};
    if (!ime || !ime->active || !ime->locate(ime->window, -1, &b) ||
        EqualRect(&ime->caret, &b.caret)) return;
    HIMC context = ImmGetContext(hwnd);
    if (!context) return;
    CANDIDATEFORM form = {0};
    form.dwStyle = CFS_EXCLUDE;
    form.ptCurrentPos.x = b.caret.left;
    form.ptCurrentPos.y = b.caret.top;
    form.rcArea = b.caret;
    if (ImmSetCandidateWindow(context, &form)) ime->caret = b.caret;
    ImmReleaseContext(hwnd, context);
}

static void nico_ime_clear(NicoQueryIme *ime) {
    ime->active = ime->result = false;
    SetRectEmpty(&ime->caret);
    ime->event(ime->window, NICO_IME_CLEAR, NULL, 0, 0);
}

static void nico_ime_cancel(HWND hwnd) {
    NicoQueryIme *ime = nico_query_ime(hwnd);
    if (!ime || !ime->active) return;
    nico_ime_clear(ime);
    HIMC context = ImmGetContext(hwnd);
    if (context) {
        ImmNotifyIME(context, NI_COMPOSITIONSTR, CPS_CANCEL, 0);
        ImmReleaseContext(hwnd, context);
    }
}

#ifdef NICO_INLINE_IME_FIXTURE
#include "../../tests/standard_vod/ime_fixture.h"
#endif

static bool nico_ime_read(HWND hwnd, NicoQueryIme *ime, WPARAM key, DWORD field) {
    bool result = field == GCS_RESULTSTR;
#ifdef NICO_INLINE_IME_FIXTURE
    if (key >= 0xe001 && key <= 0xe004)
        return nico_ime_fixture(hwnd, ime, key, field);
#else
    (void)key;
#endif
    HIMC context = ImmGetContext(hwnd);
    if (!context) return false;
    LONG bytes = ImmGetCompositionStringW(context, field, NULL, 0);
    LONG cursor = result ? 0 : ImmGetCompositionStringW(context, GCS_CURSORPOS, NULL, 0);
    bool valid = bytes >= 0 && bytes <= 65536 * 2 && bytes % 2 == 0;
    WCHAR *text = NULL;
    if (valid && bytes) {
        text = (WCHAR *)malloc((size_t)bytes);
        valid = text && ImmGetCompositionStringW(context, field, text, (DWORD)bytes) == bytes;
    }
    ImmReleaseContext(hwnd, context);
    if (cursor < 0 || cursor > bytes / 2) cursor = bytes / 2;
    bool handled = valid && ime->event(ime->window, result ? NICO_IME_RESULT : NICO_IME_MARK,
                                       text, bytes / 2, cursor);
    free(text);
    return handled;
}

static LRESULT CALLBACK nico_query_subclass(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp,
                                            UINT_PTR id, DWORD_PTR ref) {
    NicoQueryIme *ime = (NicoQueryIme *)ref;
    switch (msg) {
    case WM_NCDESTROY:
        RemoveWindowSubclass(hwnd, nico_query_subclass, id);
        RemovePropW(hwnd, nico_ime_property);
        free(ime);
        break;
    case WM_KILLFOCUS:
    case WM_LBUTTONDOWN:
        if (ime->active) nico_ime_cancel(hwnd);
        break;
    case WM_IME_REQUEST:
        if (wp == IMR_QUERYCHARPOSITION && GetFocus() == hwnd &&
            ime->event(ime->window, NICO_IME_TARGET, NULL, 0, 0))
            return nico_ime_query(hwnd, ime, (IMECHARPOSITION *)lp);
        break;
    case WM_IME_SETCONTEXT:
        if (wp && ime->event(ime->window, NICO_IME_TARGET, NULL, 0, 0))
            lp &= ~(LPARAM)ISC_SHOWUICOMPOSITIONWINDOW;
        break;
    case WM_IME_STARTCOMPOSITION:
    case WM_IME_COMPOSITION:
        if (GetFocus() != hwnd || !ime->event(ime->window, NICO_IME_TARGET, NULL, 0, 0)) break;
        if (msg == WM_IME_STARTCOMPOSITION || !ime->active) {
            ime->active = true;
            ime->result = false;
            ime->event(ime->window, NICO_IME_PLACE, NULL, 0, 0);
        }
        if (msg == WM_IME_STARTCOMPOSITION) return 0;
        if (!lp) {
            nico_ime_clear(ime);
            return 0;
        }
        if (lp & GCS_RESULTSTR) {
            if (!nico_ime_read(hwnd, ime, wp, GCS_RESULTSTR)) {
                nico_ime_clear(ime);
                break; // let Windows deliver its normal result if IMM could not be read
            }
            ime->result = true;
        }
        if (lp & (GCS_COMPSTR | GCS_CURSORPOS)) {
            nico_ime_read(hwnd, ime, wp, GCS_COMPSTR);
        }
        return 0;
    case WM_IME_CHAR:
        // A handled GCS_RESULTSTR already went through the GUI's commit callback.
        if (ime->active && ime->result) return 0;
        if (ime->active) nico_ime_clear(ime);
        break;
    case WM_IME_ENDCOMPOSITION:
        if (ime->active) {
            nico_ime_clear(ime);
            return 0;
        }
        break;
    }
    return DefSubclassProc(hwnd, msg, wp, lp);
}
#endif
