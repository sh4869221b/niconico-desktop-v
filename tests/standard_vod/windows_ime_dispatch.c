// Run only on the disposable hosted Windows test desktop. Exercise the actual
// catalog subclass on a window we own. Observe forwarding at the underlying
// WndProc. Stand-in IMM data and candidate placement avoid using an IME.
#include <windows.h>
#include <commctrl.h>
#include <imm.h>
#include <stdbool.h>
#include <stdio.h>

// Fail in the hosted console instead of waiting on an interactive dialog.
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "IME control failed at line %d: %s\n", __LINE__, #expr); ExitProcess(1); } } while (0)

static bool focused;
static unsigned starts, marks, ends, notifications, clears, previews, placements, cancels;
static DWORD flags;
static CANDIDATEFORM candidate;
static BOOL place(HIMC context, const CANDIDATEFORM *form) {
    CHECK(context && form);
    candidate = *form;
    return ++placements > 1;
}
static LONG read_preedit(HIMC context, DWORD field, void *dst, DWORD bytes) {
    CHECK(context);
    if (field == GCS_CURSORPOS) return 1;
    CHECK(field == GCS_COMPSTR);
    if (dst) {
        CHECK(bytes == 2);
        *(WCHAR *)dst = 0x306b;
    }
    return 2;
}
static BOOL cancel(HIMC context, DWORD msg, DWORD action, DWORD value) {
    CHECK(context && msg == NI_COMPOSITIONSTR && action == CPS_CANCEL && !value);
    ++cancels;
    return TRUE;
}
#define ImmGetContext(hwnd) ((HIMC)(hwnd))
#define ImmReleaseContext(hwnd, ctx) ((void)(hwnd), (void)(ctx))
#define ImmGetCompositionStringW read_preedit
#define ImmSetCandidateWindow place
#define ImmNotifyIME cancel
#include "../../cmd/niconico-desktop-v/gui_query_ime.h"

static LRESULT CALLBACK observe(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_IME_SETCONTEXT: flags = (DWORD)lp; return 1;
    case WM_IME_STARTCOMPOSITION: starts++; return 1;
    case WM_IME_COMPOSITION: marks++; return 1;
    case WM_IME_ENDCOMPOSITION: ends++; return 1;
    case WM_IME_NOTIFY:
        if (wp == IMN_OPENCANDIDATE || wp == IMN_CHANGECANDIDATE) notifications++;
        return 1;
    default: return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

static bool handle(void *hwnd, int action, unsigned short *text, int len, int cursor) {
    if (action == NICO_IME_TARGET) return focused;
    if (action == NICO_IME_PLACE) nico_ime_position(hwnd);
    if (action == NICO_IME_MARK) {
        CHECK(len == 1 && text[0] == 0x306b && cursor == 1);
        previews++;
    }
    if (action == NICO_IME_CLEAR) clears++;
    return true;
}

static bool locate(void *hwnd, int at, void *out) {
    (void)hwnd;
    // GUI width 640, client width 800. The character is at a nonzero offset
    // in a field. Keep the logical-to-client ratio separate from translation.
    return nico_ime_bounds(out, at == 0 ? 120 : 136, 40, 20, 640, 400, 24, 28, 520, 40);
}

int main(void) {
    const WCHAR name[] = L"NicoHostedComposition";
    WNDCLASSW wc = {.lpfnWndProc = observe, .lpszClassName = name, .hInstance = GetModuleHandleW(NULL)};
    CHECK(RegisterClassW(&wc));
    HWND h = CreateWindowExW(0, name, L"", WS_POPUP, 0, 0, 500, 300,
                             NULL, NULL, wc.hInstance, NULL);
    CHECK(h && SetWindowPos(h, NULL, 83, 61, 800, 500, SWP_NOZORDER | SWP_SHOWWINDOW));
    SetFocus(h);
    CHECK(GetFocus() == h && nico_ime_attach(h, h, handle, locate));
    POINT origin = {0};
    CHECK(ClientToScreen(h, &origin) && origin.x == 83 && origin.y == 61);
    // Confirm that the observer sees the complete default route when inactive.
    SendMessageW(h, WM_IME_SETCONTEXT, TRUE, ISC_SHOWUIALL);
    SendMessageW(h, WM_IME_STARTCOMPOSITION, 0, 0);
    SendMessageW(h, WM_IME_COMPOSITION, 0, GCS_COMPSTR);
    SendMessageW(h, WM_IME_ENDCOMPOSITION, 0, 0);
    CHECK(flags == ISC_SHOWUIALL && starts == 1 && marks == 1 && ends == 1 && !previews);
    focused = true;
    flags = 0;
    SendMessageW(h, WM_IME_SETCONTEXT, TRUE, ISC_SHOWUIALL);
    CHECK(flags == (ISC_SHOWUIALL & ~ISC_SHOWUICOMPOSITIONWINDOW));
    CHECK((flags & ISC_SHOWUIALLCANDIDATEWINDOW) == ISC_SHOWUIALLCANDIDATEWINDOW);
    SendMessageW(h, WM_IME_STARTCOMPOSITION, 0, 0);
    SendMessageW(h, WM_IME_COMPOSITION, 0, GCS_COMPSTR);
    SendMessageW(h, WM_IME_NOTIFY, IMN_OPENCANDIDATE, 1);
    SendMessageW(h, WM_IME_NOTIFY, IMN_CHANGECANDIDATE, 1);
    CHECK(starts == 1 && marks == 1 && previews == 1 && notifications == 2);
    CHECK(placements == 1);
    nico_ime_position(h);
    CHECK(placements == 2);
    nico_ime_position(h);
    CHECK(placements == 2 && candidate.dwStyle == CFS_EXCLUDE);
    puts("Candidate positioning retried after failure at the same coordinates and stopped after success");
    CHECK(candidate.ptCurrentPos.x == 170 && candidate.ptCurrentPos.y == 50);
    RECT caret = {170, 50, 171, 75};
    CHECK(EqualRect(&caret, &candidate.rcArea));
    IMECHARPOSITION p = {.dwSize = sizeof p, .dwCharPos = 1};
    CHECK(SendMessageW(h, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&p));
    CHECK(p.pt.x == 253 && p.pt.y == 111 && p.cLineHeight == 25);
    RECT expected = {113, 96, 763, 146};
    CHECK(EqualRect(&p.rcDocument, &expected));
    p.dwCharPos = 0;
    CHECK(SendMessageW(h, WM_IME_REQUEST, IMR_QUERYCHARPOSITION, (LPARAM)&p));
    CHECK(p.pt.x == 233 && p.pt.y == 111);
    SendMessageW(h, WM_IME_ENDCOMPOSITION, 0, 0);
    CHECK(ends == 1 && clears == 1);
    SendMessageW(h, WM_IME_STARTCOMPOSITION, 0, 0);
    SendMessageW(h, WM_IME_COMPOSITION, 0, GCS_COMPSTR);
    SetFocus(NULL);
    CHECK(!GetFocus() && clears == 2 && cancels == 1 && !nico_query_ime(h)->active);
    CHECK(DestroyWindow(h));
    puts("Hosted dispatch: active START/COMPOSITION/END not forwarded, inactive forwarded; candidate bits and both notifications preserved; focus loss cancelled");
    puts("Synthetic 125%: client (170,50), origin (83,61), screen (253,111), line 25; no provider UI exercised");
    return 0;
}
