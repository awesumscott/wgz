//! Root of the wasm32-freestanding compile check. Exports force wgz to be analyzed.
const wgz = @import("wgz");

export fn wgz_smoke() u32 {
    const inst = wgz.c.wgpuCreateInstance(null);
    wgz.c.wgpuInstanceRelease(inst);
    return 1;
}
