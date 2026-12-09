#ifndef NICO_SIGNIN_H
#define NICO_SIGNIN_H
#include <windows.h>
#include <shlobj.h>
#include <wchar.h>
#include "WebView2.h"

/* This translation unit runs only in the dedicated sign-in child process.
   WebView2 invokes the handlers on its owning STA. */
static HWND login_window;
static ICoreWebView2Controller *login_controller;
static HANDLE login_browser;
static HANDLE login_parent;
static ULONGLONG login_started;
static HRESULT login_result;
static int login_stage;
static BOOL login_offline;
static BOOL login_pending;
static BOOL login_closing;
static const wchar_t login_title[] = L"Niconico Desktop V - \u30cb\u30b3\u30cb\u30b3\u516c\u5f0f\u30ed\u30b0\u30a4\u30f3";
static const wchar_t login_url[] = L"https://account.nicovideo.jp/login";
static wchar_t login_directory[MAX_PATH];

static const IID login_env7_id = {0x43c22296,0x3bbd,0x43a4,{0x9c,0x00,0x5c,0x0d,0xf6,0xdd,0x29,0xa2}};
static const IID login_env10_id = {0xee0eb9df,0x6f12,0x46ce,{0xb5,0x3f,0x3f,0x47,0xb9,0xc9,0x28,0xe0}};
static const IID login_settings4_id = {0xcb56846c,0x4168,0x4d53,{0xb0,0x4f,0x03,0xb6,0xd6,0x79,0x6f,0xf2}};
static const IID login_web18_id = {0x7a626017,0x28be,0x49b2,{0xb8,0x65,0x3b,0xa2,0xb3,0x52,0x2d,0x90}};
static const IID login_web4_id = {0x20d02d59,0x6df2,0x42dc,{0xbd,0x06,0xf9,0x8a,0x69,0x4b,0x13,0x02}};

/* A statically allocated sink for each callback has process lifetime. */
#define LOGIN_HANDLER(type, name, ...) \
    static const IID name##_id = __VA_ARGS__; \
    static HRESULT STDMETHODCALLTYPE name##_query(type *self, REFIID id, void **out) { \
        *out = NULL; \
        if (!IsEqualIID(id, &IID_IUnknown) && !IsEqualIID(id, &name##_id)) return E_NOINTERFACE; \
        *out = self; return S_OK; \
    } \
    static ULONG STDMETHODCALLTYPE name##_ref(type *self) { (void)self; return 1; } \
    static type##Vtbl name##_vtbl = {name##_query, name##_ref, name##_ref, name##_invoke}; \
    static type name = {&name##_vtbl}

static BOOL login_parent_closed(void) {
    return login_parent && WaitForSingleObject(login_parent, 0) == WAIT_OBJECT_0;
}

static void login_fail(int stage, HRESULT hr) {
    login_stage = stage;
    login_result = hr;
    login_pending = FALSE;
    if (login_window) DestroyWindow(login_window);
}

static BOOL login_allowed(const wchar_t *url) {
    const wchar_t account[] = L"https://account.nicovideo.jp/";
    const wchar_t video[] = L"https://www.nicovideo.jp/";
    return url && (_wcsnicmp(url, account, ARRAYSIZE(account)-1) == 0 ||
                   _wcsnicmp(url, video, ARRAYSIZE(video)-1) == 0);
}

static HRESULT STDMETHODCALLTYPE login_navigation_invoke(ICoreWebView2NavigationStartingEventHandler *self,
    ICoreWebView2 *web, ICoreWebView2NavigationStartingEventArgs *args) {
    (void)self; (void)web;
    LPWSTR uri = NULL;
    HRESULT hr = ICoreWebView2NavigationStartingEventArgs_get_Uri(args, &uri);
    BOOL allowed = SUCCEEDED(hr) && login_allowed(uri);
    CoTaskMemFree(uri);
    return ICoreWebView2NavigationStartingEventArgs_put_Cancel(args, !allowed);
}
LOGIN_HANDLER(ICoreWebView2NavigationStartingEventHandler, login_navigation,
    {0x9adbe429,0xf36d,0x432b,{0x9d,0xdc,0xf8,0x88,0x1f,0xbd,0x76,0xe3}});

static HRESULT STDMETHODCALLTYPE login_popup_invoke(ICoreWebView2NewWindowRequestedEventHandler *self,
    ICoreWebView2 *web, ICoreWebView2NewWindowRequestedEventArgs *args) {
    (void)self; (void)web;
    return ICoreWebView2NewWindowRequestedEventArgs_put_Handled(args, TRUE);
}
LOGIN_HANDLER(ICoreWebView2NewWindowRequestedEventHandler, login_popup,
    {0xd4c185fe,0xc81c,0x4989,{0x97,0xaf,0x2d,0x3f,0xa7,0xab,0x56,0x51}});

static HRESULT STDMETHODCALLTYPE login_permission_invoke(ICoreWebView2PermissionRequestedEventHandler *self,
    ICoreWebView2 *web, ICoreWebView2PermissionRequestedEventArgs *args) {
    (void)self; (void)web;
    return ICoreWebView2PermissionRequestedEventArgs_put_State(args, COREWEBVIEW2_PERMISSION_STATE_DENY);
}
LOGIN_HANDLER(ICoreWebView2PermissionRequestedEventHandler, login_permission,
    {0x15e1c6a3,0xc72a,0x4df3,{0x91,0xd7,0xd0,0x97,0xfb,0xec,0x6b,0xfd}});

static HRESULT STDMETHODCALLTYPE login_download_invoke(ICoreWebView2DownloadStartingEventHandler *self,
    ICoreWebView2 *web, ICoreWebView2DownloadStartingEventArgs *args) {
    (void)self; (void)web;
    ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
    return ICoreWebView2DownloadStartingEventArgs_put_Cancel(args, TRUE);
}
LOGIN_HANDLER(ICoreWebView2DownloadStartingEventHandler, login_download,
    {0xefedc989,0xc396,0x41ca,{0x83,0xf7,0x07,0xf8,0x45,0xa5,0x57,0x24}});

static HRESULT STDMETHODCALLTYPE login_external_invoke(ICoreWebView2LaunchingExternalUriSchemeEventHandler *self,
    ICoreWebView2 *web, ICoreWebView2LaunchingExternalUriSchemeEventArgs *args) {
    (void)self; (void)web;
    return ICoreWebView2LaunchingExternalUriSchemeEventArgs_put_Cancel(args, TRUE);
}
LOGIN_HANDLER(ICoreWebView2LaunchingExternalUriSchemeEventHandler, login_external,
    {0x74f712e0,0x8165,0x43a9,{0xa1,0x3f,0x0c,0xce,0x59,0x7e,0x75,0xdf}});

static HRESULT STDMETHODCALLTYPE login_loaded_invoke(ICoreWebView2NavigationCompletedEventHandler *self,
    ICoreWebView2 *web, ICoreWebView2NavigationCompletedEventArgs *args) {
    (void)self;
    BOOL success = FALSE;
    LPWSTR title = NULL;
    HRESULT hr = ICoreWebView2NavigationCompletedEventArgs_get_IsSuccess(args, &success);
    if (SUCCEEDED(hr) && success) hr = ICoreWebView2_get_DocumentTitle(web, &title);
    if (SUCCEEDED(hr) && success && title && wcscmp(title, L"Local check") == 0)
        PostMessageW(login_window, WM_CLOSE, 0, 0);
    else
        login_fail(8, FAILED(hr) ? hr : E_FAIL);
    CoTaskMemFree(title);
    return S_OK;
}
LOGIN_HANDLER(ICoreWebView2NavigationCompletedEventHandler, login_loaded,
    {0xd33a35bf,0x1c49,0x4f98,{0x93,0xab,0x00,0x6e,0x05,0x33,0xfe,0x1c}});

static HRESULT login_configure(ICoreWebView2 *web) {
    ICoreWebView2Settings *settings = NULL;
    ICoreWebView2Settings4 *private_settings = NULL;
    ICoreWebView2_4 *downloads = NULL;
    ICoreWebView2_18 *protocols = NULL;
    EventRegistrationToken token;
    HRESULT hr = ICoreWebView2_get_Settings(web, &settings);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings_put_AreDevToolsEnabled(settings, FALSE);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings_put_AreDefaultContextMenusEnabled(settings, FALSE);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings_put_IsWebMessageEnabled(settings, FALSE);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings_put_AreHostObjectsAllowed(settings, FALSE);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings_QueryInterface(settings, &login_settings4_id, (void **)&private_settings);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings4_put_IsPasswordAutosaveEnabled(private_settings, FALSE);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Settings4_put_IsGeneralAutofillEnabled(private_settings, FALSE);
    if (private_settings) ICoreWebView2Settings4_Release(private_settings);
    if (settings) ICoreWebView2Settings_Release(settings);
    // The offline entry only loads a fixed HTML string. Normal sign-in
    // subscribes before it navigates and allows only the official origins.
    if (SUCCEEDED(hr) && !login_offline)
        hr = ICoreWebView2_add_NavigationStarting(web, &login_navigation, &token);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_add_NewWindowRequested(web, &login_popup, &token);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_add_PermissionRequested(web, &login_permission, &token);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_QueryInterface(web, &login_web4_id, (void **)&downloads);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_4_add_DownloadStarting(downloads, &login_download, &token);
    if (downloads) ICoreWebView2_4_Release(downloads);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_QueryInterface(web, &login_web18_id, (void **)&protocols);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_18_add_LaunchingExternalUriScheme(protocols, &login_external, &token);
    if (protocols) ICoreWebView2_18_Release(protocols);
    if (SUCCEEDED(hr) && login_offline)
        hr = ICoreWebView2_add_NavigationCompleted(web, &login_loaded, &token);
    return hr;
}

static HRESULT STDMETHODCALLTYPE login_created_invoke(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *self,
    HRESULT result, ICoreWebView2Controller *controller) {
    (void)self;
    login_pending = FALSE;
    if (login_parent_closed()) login_closing = TRUE;
    if (FAILED(result) || !controller) {
        login_fail(6, FAILED(result) ? result : E_POINTER);
        return S_OK;
    }
    login_controller = controller;
    ICoreWebView2Controller_AddRef(controller);
    ICoreWebView2 *web = NULL;
    UINT32 pid = 0;
    HRESULT hr = ICoreWebView2Controller_get_CoreWebView2(controller, &web);
    if (SUCCEEDED(hr)) hr = ICoreWebView2_get_BrowserProcessId(web, &pid);
    if (SUCCEEDED(hr) && pid) login_browser = OpenProcess(SYNCHRONIZE, FALSE, pid);
    if (SUCCEEDED(hr) && !login_browser) hr = E_ACCESSDENIED;
    if (SUCCEEDED(hr) && !login_closing) hr = login_configure(web);
    RECT bounds;
    GetClientRect(login_window, &bounds);
    if (SUCCEEDED(hr) && !login_closing) hr = ICoreWebView2Controller_put_Bounds(controller, bounds);
    if (SUCCEEDED(hr) && !login_closing) hr = ICoreWebView2Controller_put_IsVisible(controller, TRUE);
    if (SUCCEEDED(hr) && !login_closing) {
        if (login_offline) hr = ICoreWebView2_NavigateToString(web, L"<!doctype html><title>Local check</title>");
        else hr = ICoreWebView2_Navigate(web, login_url);
    }
    if (web) ICoreWebView2_Release(web);
    if (FAILED(hr)) login_fail(7, hr);
    else if (login_closing) PostMessageW(login_window, WM_CLOSE, 0, 0);
    return S_OK;
}
LOGIN_HANDLER(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, login_created,
    {0x6c4819f3,0xc9b7,0x4260,{0x81,0x27,0xc9,0xf5,0xbd,0xe7,0xf6,0x8c}});

static HRESULT STDMETHODCALLTYPE login_env_invoke(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *self,
    HRESULT result, ICoreWebView2Environment *env) {
    (void)self;
    ICoreWebView2Environment7 *profile = NULL;
    ICoreWebView2Environment10 *private_env = NULL;
    ICoreWebView2ControllerOptions *options = NULL;
    LPWSTR resolved = NULL;
    HRESULT hr = result;
    if (SUCCEEDED(hr) && !env) hr = E_POINTER;
    if (SUCCEEDED(hr)) hr = ICoreWebView2Environment_QueryInterface(env, &login_env7_id, (void **)&profile);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Environment7_get_UserDataFolder(profile, &resolved);
    if (SUCCEEDED(hr) && (!resolved || _wcsicmp(resolved, login_directory) != 0)) hr = E_ACCESSDENIED;
    CoTaskMemFree(resolved);
    if (profile) ICoreWebView2Environment7_Release(profile);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Environment_QueryInterface(env, &login_env10_id, (void **)&private_env);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Environment10_CreateCoreWebView2ControllerOptions(private_env, &options);
    if (SUCCEEDED(hr)) hr = ICoreWebView2ControllerOptions_put_IsInPrivateModeEnabled(options, TRUE);
    if (SUCCEEDED(hr)) hr = ICoreWebView2Environment10_CreateCoreWebView2ControllerWithOptions(private_env, login_window, options, &login_created);
    if (options) ICoreWebView2ControllerOptions_Release(options);
    if (private_env) ICoreWebView2Environment10_Release(private_env);
    if (FAILED(hr)) login_fail(5, hr);
    return S_OK;
}
LOGIN_HANDLER(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, login_env,
    {0x4e8a3389,0xc9d8,0x4bd2,{0xb6,0xb5,0x12,0x4f,0xee,0x6c,0xc1,0x4d}});

static LRESULT CALLBACK login_wndproc(HWND window, UINT msg, WPARAM wparam, LPARAM lparam) {
    switch (msg) {
        case WM_SIZE:
            if (login_controller) {
                RECT bounds;
                GetClientRect(window, &bounds);
                ICoreWebView2Controller_put_Bounds(login_controller, bounds);
            }
            return 0;
        case WM_CLOSE:
            if (login_pending) {
                login_closing = TRUE;
                ShowWindow(window, SW_HIDE);
            } else {
                DestroyWindow(window);
            }
            return 0;
        case WM_TIMER:
            if (login_parent_closed() && !login_closing) PostMessageW(window, WM_CLOSE, 0, 0);
            if ((login_pending || login_offline) && GetTickCount64() - login_started >= 20000)
                login_fail(8, HRESULT_FROM_WIN32(ERROR_TIMEOUT));
            return 0;
        case WM_DESTROY:
            login_window = NULL;
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(window, msg, wparam, lparam);
}

static HRESULT login_profile(void) {
    PWSTR local = NULL;
    GUID nonce;
    wchar_t suffix[40];
    HRESULT hr = SHGetKnownFolderPath(&FOLDERID_LocalAppData, 0, NULL, &local);
    if (SUCCEEDED(hr)) {
        wchar_t drive[4] = {local[0], local[1], L'\\', 0};
        if (drive[1] != L':' || GetDriveTypeW(drive) != DRIVE_FIXED) hr = E_ACCESSDENIED;
    }
    if (SUCCEEDED(hr)) hr = CoCreateGuid(&nonce);
    if (SUCCEEDED(hr) && !StringFromGUID2(&nonce, suffix, ARRAYSIZE(suffix))) hr = E_FAIL;
    if (SUCCEEDED(hr) && wcslen(local) + wcslen(suffix) + 22 >= ARRAYSIZE(login_directory))
        hr = HRESULT_FROM_WIN32(ERROR_BUFFER_OVERFLOW);
    if (SUCCEEDED(hr)) {
        wcscpy(login_directory, local);
        wcscat(login_directory, L"\\NiconicoV-login-");
        wcscat(login_directory, suffix);
        if (!CreateDirectoryW(login_directory, NULL)) {
            hr = HRESULT_FROM_WIN32(GetLastError());
            login_directory[0] = 0;
        }
    }
    CoTaskMemFree(local);
    return hr;
}

static HRESULT login_remove_profile(void) {
    if (!login_directory[0]) return S_OK;
    /* The path belongs to this invocation. The buffer has a second trailing NUL. */
    SHFILEOPSTRUCTW action = {0};
    action.wFunc = FO_DELETE;
    action.pFrom = login_directory;
    action.fFlags = FOF_SILENT | FOF_NOCONFIRMATION | FOF_NOERRORUI;
    int result = SHFileOperationW(&action);
    if (result || action.fAnyOperationsAborted)
        return HRESULT_FROM_WIN32(result ? result : ERROR_CANCELLED);
    if (GetFileAttributesW(login_directory) != INVALID_FILE_ATTRIBUTES)
        return HRESULT_FROM_WIN32(ERROR_DIR_NOT_EMPTY);
    return S_OK;
}

static HRESULT login_wait_for_browser(void) {
    if (!login_browser) return S_OK;
    ULONGLONG deadline = GetTickCount64() + 12000;
    while (GetTickCount64() < deadline) {
        DWORD result = MsgWaitForMultipleObjects(1, &login_browser, FALSE, 100, QS_ALLINPUT);
        if (result == WAIT_OBJECT_0) return S_OK;
        if (result == WAIT_FAILED) return HRESULT_FROM_WIN32(GetLastError());
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
}

static int nico_signin(int offline, int parent, int *stage) {
    typedef HRESULT (STDAPICALLTYPE *CreateEnvironment)(PCWSTR, PCWSTR, ICoreWebView2EnvironmentOptions *,
        ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *);
    wchar_t exe[MAX_PATH];
    DWORD size = GetModuleFileNameW(NULL, exe, ARRAYSIZE(exe));
    *stage = 1;
    if (!size || size >= ARRAYSIZE(exe) || !wcsrchr(exe, L'\\')) return E_FAIL;
    wchar_t *name = wcsrchr(exe, L'\\') + 1;
    if (name - exe + 20 >= ARRAYSIZE(exe)) return E_FAIL;
    wcscpy(name, L"WebView2Loader.dll");
    /* These overrides can redirect the runtime, its data, or its flags. */
    if (GetEnvironmentVariableW(L"WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", NULL, 0) ||
        GetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", NULL, 0) ||
        GetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", NULL, 0))
        return E_ACCESSDENIED;
    HMODULE loader = LoadLibraryExW(exe, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!loader) return HRESULT_FROM_WIN32(GetLastError());
    CreateEnvironment create_environment = (CreateEnvironment)(void *)GetProcAddress(loader, "CreateCoreWebView2EnvironmentWithOptions");
    if (!create_environment) return HRESULT_FROM_WIN32(ERROR_PROC_NOT_FOUND);
    *stage = 2;
    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    if (FAILED(hr)) return hr;
    if (offline && (!login_allowed(login_url) || !login_allowed(L"https://www.nicovideo.jp/") ||
        login_allowed(L"http://account.nicovideo.jp/login") || login_allowed(L"https://example.invalid/"))) return E_FAIL;
    if (parent > 0) {
        login_parent = OpenProcess(SYNCHRONIZE, FALSE, (DWORD)parent);
        if (!login_parent || login_parent_closed()) return E_ABORT;
    }
    *stage = 3;
    hr = login_profile();
    if (FAILED(hr)) return hr;
    *stage = 4;
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = login_wndproc;
    wc.hInstance = instance;
    wc.lpszClassName = L"NicoVOfficialLogin";
    wc.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    login_offline = offline != 0;
    if (!RegisterClassW(&wc)) hr = HRESULT_FROM_WIN32(GetLastError());
    if (SUCCEEDED(hr)) {
        login_window = CreateWindowExW(0, wc.lpszClassName, login_title, WS_OVERLAPPEDWINDOW,
            CW_USEDEFAULT, CW_USEDEFAULT, 770, 730, NULL, NULL, instance, NULL);
        if (!login_window) hr = HRESULT_FROM_WIN32(GetLastError());
    }
    if (SUCCEEDED(hr)) {
        ShowWindow(login_window, SW_SHOW);
        login_started = GetTickCount64();
        SetTimer(login_window, 1, 250, NULL);
        login_pending = TRUE;
        hr = create_environment(NULL, login_directory, NULL, &login_env);
        if (SUCCEEDED(hr)) {
            MSG message;
            int got;
            while ((got = GetMessageW(&message, NULL, 0, 0)) > 0) {
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
            hr = got < 0 ? HRESULT_FROM_WIN32(GetLastError()) : login_result;
            if (login_stage) *stage = login_stage;
        } else {
            DestroyWindow(login_window);
        }
    }
    if (login_controller) {
        ICoreWebView2Controller_Close(login_controller);
        ICoreWebView2Controller_Release(login_controller);
    }
    HRESULT wait = login_wait_for_browser();
    CoUninitialize();
    if (login_browser) CloseHandle(login_browser);
    if (login_parent) CloseHandle(login_parent);
    if (FAILED(wait)) {
        *stage = 9;
        return wait;
    }
    HRESULT clear = login_remove_profile();
    if (FAILED(clear)) {
        *stage = 10;
        return clear;
    }
    return hr;
}
#endif
