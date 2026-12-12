#ifndef NICONICO_MF_LOCAL_H
#define NICONICO_MF_LOCAL_H
#ifndef COBJMACROS
#define COBJMACROS
#endif
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfmediaengine.h>
#include <d3d11.h>
#include <d3d10.h>
#include <shlwapi.h>
#include <oleauto.h>
#include <stdlib.h>
#include <math.h>
typedef HRESULT (WINAPI *NicoMFStartup)(ULONG, DWORD);
typedef HRESULT (WINAPI *NicoMFShutdown)(void);
typedef HRESULT (WINAPI *NicoMFCreateManager)(UINT *, IMFDXGIDeviceManager **);
typedef HRESULT (WINAPI *NicoMFCreateAttributes)(IMFAttributes **, UINT32);
typedef HRESULT (WINAPI *NicoMFCreateByteStream)(IUnknown *, IMFByteStream **);

typedef struct NicoNotify {
    IMFMediaEngineNotify iface;
    LONG refs;
    LONG seek_pending;
} NicoNotify;

static HRESULT STDMETHODCALLTYPE nico_mf_query(IMFMediaEngineNotify *self, REFIID iid, void **out) {
    if (!out) return E_POINTER;
    *out = NULL;
    if (!IsEqualIID(iid, &IID_IUnknown) && !IsEqualIID(iid, &IID_IMFMediaEngineNotify)) return E_NOINTERFACE;
    *out = self;
    IMFMediaEngineNotify_AddRef(self);
    return S_OK;
}
static ULONG STDMETHODCALLTYPE nico_mf_addref(IMFMediaEngineNotify *self) {
    return (ULONG)InterlockedIncrement(&((NicoNotify *)self)->refs);
}
static ULONG STDMETHODCALLTYPE nico_mf_release(IMFMediaEngineNotify *self) {
    LONG count = InterlockedDecrement(&((NicoNotify *)self)->refs);
    if (!count) free(self);
    return (ULONG)count;
}
static HRESULT STDMETHODCALLTYPE nico_mf_event(IMFMediaEngineNotify *self, DWORD event, DWORD_PTR p, DWORD q) {
    (void)p; (void)q;
    if (event == MF_MEDIA_ENGINE_EVENT_SEEKED)
        InterlockedExchange(&((NicoNotify *)self)->seek_pending, 0);
    return S_OK;
}
static IMFMediaEngineNotifyVtbl nico_mf_notify = {
    nico_mf_query, nico_mf_addref, nico_mf_release, nico_mf_event
};

typedef struct NicoMf {
    IMFMediaEngine *engine;
    NicoNotify *notify;
    IMFByteStream *bytes;
    ID3D11Device *device;
    ID3D11DeviceContext *context;
    IMFDXGIDeviceManager *manager;
    ID3D11Texture2D *target;
    ID3D11Texture2D *staging;
    HMODULE platform;
    NicoMFShutdown shutdown;
    BOOL com, mf, warp;
#ifdef NICO_MF_VOLUME_PROBE
    BOOL volume_reported;
#endif
} NicoMf;

#ifdef NICO_MF_VOLUME_PROBE
#include <stdio.h>
static void nico_mf_report_volume(NicoMf *p, const char *phase) {
    wchar_t path[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"NICO_MF_VOLUME_TRACE", path, MAX_PATH);
    if (!n || n >= MAX_PATH) return;
    FILE *trace = _wfopen(path, L"ab");
    if (trace) {
        fprintf(trace, "%s %.8f\n", phase, IMFMediaEngine_GetVolume(p->engine));
        fclose(trace);
    }
}
#endif

static void nico_mf_close(NicoMf *player) {
    if (!player) return;
    if (player->engine) {
        IMFMediaEngine_Shutdown(player->engine);
        IMFMediaEngine_Release(player->engine);
    }
    if (player->notify) IMFMediaEngineNotify_Release(&player->notify->iface);
    if (player->bytes) IMFByteStream_Release(player->bytes);
    if (player->staging) ID3D11Texture2D_Release(player->staging);
    if (player->target) ID3D11Texture2D_Release(player->target);
    if (player->manager) IMFDXGIDeviceManager_Release(player->manager);
    if (player->context) ID3D11DeviceContext_Release(player->context);
    if (player->device) ID3D11Device_Release(player->device);
    if (player->mf) player->shutdown();
    if (player->platform) FreeLibrary(player->platform);
    if (player->com) CoUninitialize();
    free(player);
}

static HRESULT nico_mf_open(const BYTE *data, UINT size, const wchar_t *relay_url,
                            double volume, int paused, NicoMf **out, int *step) {
    *out = NULL;
    *step = 1;
    if (!(volume >= 0.0 && volume <= 1.0)) return E_INVALIDARG;
    NicoMf *p = calloc(1, sizeof(*p));
    if (!p) return E_OUTOFMEMORY;
    IMFAttributes *attrs = NULL;
    IMFMediaEngineClassFactory *factory = NULL;
    IMFMediaEngineEx *ex = NULL;
    IStream *stream = NULL;
    NicoNotify *notify = NULL;
    BSTR name = NULL;
    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) goto finish;
    p->com = SUCCEEDED(hr);
    *step = 2;
    p->platform = LoadLibraryExW(L"mfplat.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!p->platform) { hr = HRESULT_FROM_WIN32(GetLastError()); goto finish; }
    NicoMFStartup startup = (NicoMFStartup)GetProcAddress(p->platform, "MFStartup");
    p->shutdown = (NicoMFShutdown)GetProcAddress(p->platform, "MFShutdown");
    NicoMFCreateManager manager = (NicoMFCreateManager)GetProcAddress(p->platform, "MFCreateDXGIDeviceManager");
    NicoMFCreateAttributes attributes = (NicoMFCreateAttributes)GetProcAddress(p->platform, "MFCreateAttributes");
    NicoMFCreateByteStream bytestream = (NicoMFCreateByteStream)GetProcAddress(p->platform, "MFCreateMFByteStreamOnStreamEx");
    if (!startup || !p->shutdown || !manager || !attributes || !bytestream) {
        hr = HRESULT_FROM_WIN32(ERROR_PROC_NOT_FOUND);
        goto finish;
    }
    if (FAILED(hr = startup(MF_VERSION, MFSTARTUP_FULL))) goto finish;
    p->mf = TRUE;
    *step = 3;
    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
    hr = D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, flags,
                           NULL, 0, D3D11_SDK_VERSION, &p->device, NULL, &p->context);
    if (FAILED(hr)) {
        p->warp = TRUE;
        hr = D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_WARP, NULL, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                               NULL, 0, D3D11_SDK_VERSION, &p->device, NULL, &p->context);
    }
    if (FAILED(hr)) goto finish;
    ID3D10Multithread *threads = NULL;
    if (FAILED(hr = ID3D11Device_QueryInterface(p->device, &IID_ID3D10Multithread, (void **)&threads))) goto finish;
    ID3D10Multithread_SetMultithreadProtected(threads, TRUE);
    ID3D10Multithread_Release(threads);
    *step = 4;
    UINT reset;
    if (FAILED(hr = manager(&reset, &p->manager))) goto finish;
    if (FAILED(hr = IMFDXGIDeviceManager_ResetDevice(p->manager, (IUnknown *)p->device, reset))) goto finish;
    *step = 5;
    if (FAILED(hr = attributes(&attrs, 3))) goto finish;
    notify = calloc(1, sizeof(*notify));
    if (!notify) { hr = E_OUTOFMEMORY; goto finish; }
    notify->iface.lpVtbl = &nico_mf_notify;
    notify->refs = 1;
    p->notify = notify;
    if (FAILED(hr = IMFAttributes_SetUnknown(attrs, &MF_MEDIA_ENGINE_CALLBACK, (IUnknown *)&notify->iface))
        || FAILED(hr = IMFAttributes_SetUnknown(attrs, &MF_MEDIA_ENGINE_DXGI_MANAGER, (IUnknown *)p->manager))
        || FAILED(hr = IMFAttributes_SetUINT32(attrs, &MF_MEDIA_ENGINE_VIDEO_OUTPUT_FORMAT, DXGI_FORMAT_B8G8R8A8_UNORM))) goto finish;
    *step = 6;
    if (FAILED(hr = CoCreateInstance(&CLSID_MFMediaEngineClassFactory, NULL, CLSCTX_INPROC_SERVER,
                                    &IID_IMFMediaEngineClassFactory, (void **)&factory))) goto finish;
    if (FAILED(hr = IMFMediaEngineClassFactory_CreateInstance(factory, 0, attrs, &p->engine))) goto finish;
    *step = 7;
    if (FAILED(hr = IMFMediaEngine_SetVolume(p->engine, volume))
        || FAILED(hr = IMFMediaEngine_SetAutoPlay(p->engine, !paused))) goto finish;
#ifdef NICO_MF_VOLUME_PROBE
    nico_mf_report_volume(p, "source");
#endif
    if (relay_url) {
        name = SysAllocString(relay_url);
        hr = name ? IMFMediaEngine_SetSource(p->engine, name) : E_OUTOFMEMORY;
        goto finish;
    }
    stream = SHCreateMemStream(data, size);
    name = SysAllocString(L"clip.mp4");
    if (!stream || !name) { hr = E_OUTOFMEMORY; goto finish; }
    if (FAILED(hr = bytestream((IUnknown *)stream, &p->bytes))
        || FAILED(hr = IMFMediaEngine_QueryInterface(p->engine, &IID_IMFMediaEngineEx, (void **)&ex))) goto finish;
    hr = IMFMediaEngineEx_SetSourceFromByteStream(ex, p->bytes, name);
finish:
    if (name) SysFreeString(name);
    if (ex) IMFMediaEngineEx_Release(ex);
    if (stream) IStream_Release(stream);
    if (factory) IMFMediaEngineClassFactory_Release(factory);
    if (attrs) IMFAttributes_Release(attrs);
    if (SUCCEEDED(hr)) *out = p;
    else nico_mf_close(p);
    return hr;
}

typedef struct NicoMfState {
    double position, duration;
    int ready, paused, seeking, seek_pending, ended, audio, video, warp, error, extended;
    DWORD width, height;
} NicoMfState;

static void nico_mf_state(NicoMf *p, NicoMfState *state) {
    IMFMediaEngine *e = p->engine;
    LONG pending = InterlockedCompareExchange(&p->notify->seek_pending, 0, 0);
    state->position = IMFMediaEngine_GetCurrentTime(e);
    state->duration = IMFMediaEngine_GetDuration(e);
    state->ready = IMFMediaEngine_GetReadyState(e) >= 2 /* HAVE_CURRENT_DATA */;
#ifdef NICO_MF_VOLUME_PROBE
    if (state->ready && !p->volume_reported) {
        nico_mf_report_volume(p, "ready");
        p->volume_reported = TRUE;
    }
#endif
    state->paused = IMFMediaEngine_IsPaused(e);
    state->seeking = IMFMediaEngine_IsSeeking(e);
    state->seek_pending = pending || InterlockedCompareExchange(&p->notify->seek_pending, 0, 0);
    state->ended = IMFMediaEngine_IsEnded(e);
    state->audio = IMFMediaEngine_HasAudio(e);
    state->video = IMFMediaEngine_HasVideo(e);
    state->warp = p->warp;
    if (state->video) IMFMediaEngine_GetNativeVideoSize(e, &state->width, &state->height);
    IMFMediaError *error = NULL;
    if (SUCCEEDED(IMFMediaEngine_GetError(e, &error)) && error) {
        state->error = IMFMediaError_GetErrorCode(error);
        state->extended = IMFMediaError_GetExtendedErrorCode(error);
        IMFMediaError_Release(error);
    }
}

static HRESULT nico_mf_play(NicoMf *p) { return IMFMediaEngine_Play(p->engine); }
static HRESULT nico_mf_pause(NicoMf *p) { return IMFMediaEngine_Pause(p->engine); }
static HRESULT nico_mf_volume(NicoMf *p, double level) { return IMFMediaEngine_SetVolume(p->engine, level); }
static HRESULT nico_mf_rate(NicoMf *p, double requested, double *actual) {
    // Play() may restore the engine's default after a paused seek. Keep the
    // session default and current speed together, including on rejection.
    double previous = IMFMediaEngine_GetDefaultPlaybackRate(p->engine);
    HRESULT hr = IMFMediaEngine_SetDefaultPlaybackRate(p->engine, requested);
    if (SUCCEEDED(hr)) {
        hr = IMFMediaEngine_SetPlaybackRate(p->engine, requested);
        if (FAILED(hr)) IMFMediaEngine_SetDefaultPlaybackRate(p->engine, previous);
    }
    *actual = IMFMediaEngine_GetPlaybackRate(p->engine);
    if (SUCCEEDED(hr) && *actual != requested)
        IMFMediaEngine_SetDefaultPlaybackRate(p->engine, *actual);
    return hr;
}
static HRESULT nico_mf_seek(NicoMf *p, double at) {
    if (at == IMFMediaEngine_GetCurrentTime(p->engine)) return S_OK;
    InterlockedExchange(&p->notify->seek_pending, 1);
    HRESULT hr = IMFMediaEngine_SetCurrentTime(p->engine, at);
    if (FAILED(hr)) InterlockedExchange(&p->notify->seek_pending, 0);
    return hr;
}

static HRESULT nico_mf_frame(NicoMf *p, BYTE *rgba, int width, int height, LONGLONG *pts) {
    HRESULT hr = IMFMediaEngine_OnVideoStreamTick(p->engine, pts);
    if (hr != S_OK) return hr;
    if (!p->target) {
        D3D11_TEXTURE2D_DESC desc = {0};
        desc.Width = width; desc.Height = height; desc.MipLevels = 1; desc.ArraySize = 1;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM; desc.SampleDesc.Count = 1;
        desc.BindFlags = D3D11_BIND_RENDER_TARGET;
        if (FAILED(hr = ID3D11Device_CreateTexture2D(p->device, &desc, NULL, &p->target))) return hr;
        desc.Usage = D3D11_USAGE_STAGING; desc.BindFlags = 0; desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        if (FAILED(hr = ID3D11Device_CreateTexture2D(p->device, &desc, NULL, &p->staging))) {
            ID3D11Texture2D_Release(p->target);
            p->target = NULL;
            return hr;
        }
    }
    RECT rect = {0, 0, width, height};
    MFARGB border = {0, 0, 0, 255};
    hr = IMFMediaEngine_TransferVideoFrame(p->engine, (IUnknown *)p->target, NULL, &rect, &border);
    if (hr != S_OK) return hr;
    ID3D11DeviceContext_CopyResource(p->context, (ID3D11Resource *)p->staging, (ID3D11Resource *)p->target);
    D3D11_MAPPED_SUBRESOURCE mapped;
    hr = ID3D11DeviceContext_Map(p->context, (ID3D11Resource *)p->staging, 0, D3D11_MAP_READ, 0, &mapped);
    if (FAILED(hr)) return hr;
    for (int y = 0; y < height; ++y) {
        const BYTE *in = (const BYTE *)mapped.pData + (size_t)y * mapped.RowPitch;
        for (int x = 0; x < width; ++x, in += 4, rgba += 4) {
            rgba[0] = in[2]; rgba[1] = in[1]; rgba[2] = in[0]; rgba[3] = 255;
        }
    }
    ID3D11DeviceContext_Unmap(p->context, (ID3D11Resource *)p->staging, 0);
    return S_OK;
}
#endif
