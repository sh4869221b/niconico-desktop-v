#pragma once
#include <windows.h>
#include <mmdeviceapi.h>
#include <wrl.h>
#include <filesystem>
#include <fstream>

using Microsoft::WRL::ComPtr;
using std::wstring;

static bool verified(const wstring &path, const char *expected) {
    std::ifstream file(std::filesystem::path(path), std::ios::binary);
    HCRYPTPROV provider{};
    HCRYPTHASH hash{};
    if (!file || !CryptAcquireContextW(&provider, nullptr, nullptr, PROV_RSA_AES, CRYPT_VERIFYCONTEXT))
        return false;
    bool ok = CryptCreateHash(provider, CALG_SHA_256, 0, 0, &hash);
    char data[32768];
    while (ok && file.read(data, sizeof(data)).gcount() > 0)
        ok = CryptHashData(hash, reinterpret_cast<BYTE *>(data), DWORD(file.gcount()), 0);
    BYTE bytes[32];
    DWORD size = sizeof(bytes);
    ok = ok && file.eof() && CryptGetHashParam(hash, HP_HASHVAL, bytes, &size, 0) && size == sizeof(bytes);
    if (hash) CryptDestroyHash(hash);
    CryptReleaseContext(provider, 0);
    if (!ok) return false;
    char hex[65]{};
    for (int i = 0; i < 32; ++i) sprintf_s(hex + 2*i, 3, "%02x", unsigned(bytes[i]));
    return !strcmp(hex, expected);
}

// Read-only service state. 0 means query unavailable, 1 stopped, 4 running.
static DWORD service(const wchar_t *name) {
    auto manager = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
    if (!manager) return 0;
    auto svc = OpenServiceW(manager, name, SERVICE_QUERY_STATUS);
    SERVICE_STATUS status{};
    if (svc) {
        if (!QueryServiceStatus(svc, &status)) status.dwCurrentState = 0;
        CloseServiceHandle(svc);
    }
    CloseServiceHandle(manager);
    return status.dwCurrentState;
}

struct HostAudio {
    DWORD audio, builder;
    HRESULT hr;
    int active_render;

    bool unavailable() const {
        return audio == SERVICE_STOPPED || builder == SERVICE_STOPPED || active_render == 0;
    }
};

static HostAudio host_audio() {
    DWORD audio = service(L"Audiosrv"), builder = service(L"AudioEndpointBuilder");
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDeviceCollection> active;
    UINT count = 0;
    auto hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                               IID_PPV_ARGS(&devices));
    if (SUCCEEDED(hr)) hr = devices->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &active);
    if (SUCCEEDED(hr)) hr = active->GetCount(&count);
    return {audio, builder, hr, SUCCEEDED(hr) ? int(count) : -1};
}
