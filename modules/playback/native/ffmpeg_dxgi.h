#ifndef NICO_FFMPEG_DXGI_H
#define NICO_FFMPEG_DXGI_H

#include <dxgi.h>

/* Match FFmpeg's DXGI ordinal, then enumerate all PCI IDs to refuse ambiguity.
 * The temporary adapter references never escape this call. */
static int nico_ffmpeg_dxgi(unsigned int *pci, unsigned int *software, int capacity) {
    IDXGIFactory1 *factory = NULL;
    const GUID iid_factory = {0x770aae78, 0xf26f, 0x4dba, {0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87}};
    if (FAILED(CreateDXGIFactory1(&iid_factory, (void **)&factory))) return -1;
    int result = -1;
    for (int i = 0; i <= capacity; ++i) {
        IDXGIAdapter1 *adapter = NULL;
        HRESULT hr = factory->lpVtbl->EnumAdapters1(factory, (UINT)i, &adapter);
        if (hr == DXGI_ERROR_NOT_FOUND) {
            result = i;
            break;
        }
        if (FAILED(hr)) break;
        DXGI_ADAPTER_DESC1 desc;
        hr = adapter->lpVtbl->GetDesc1(adapter, &desc);
        adapter->lpVtbl->Release(adapter);
        if (FAILED(hr) || i == capacity) break;
        pci[i] = (desc.VendorId << 16) | (desc.DeviceId & 0xffff);
        software[i] = desc.Flags != DXGI_ADAPTER_FLAG_NONE;
    }
    factory->lpVtbl->Release(factory);
    return result;
}
#endif
