// Translated by build.zig into the "c" module. Native builds also get wgpu-native's
// extension header (wgpu.h); wasm builds only see the standard webgpu.h.
#define WGPU_SKIP_PROCS
#include <webgpu/webgpu.h>
#ifdef WGZ_NATIVE
#include <webgpu/wgpu.h>
#endif
