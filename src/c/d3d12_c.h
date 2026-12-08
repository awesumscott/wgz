// Translated by build.zig into the port's "d3d12_c" module (`translateD3d12`): the D3D12, DXGI 1.6 and debug-layer interfaces
// (D3D12's and DXGI's) in C style (calls go through `lpVtbl`). No import library is linked: d3d12.dll and dxgi.dll are loaded at
// runtime, and the IIDs, which the headers declare extern (dxguid), are defined in src/port/d3d12.zig.
#define WIN32_LEAN_AND_MEAN
#include <d3d12.h>
#include <dxgi1_6.h>
#include <d3d12sdklayers.h>
#include <dxgidebug.h>
