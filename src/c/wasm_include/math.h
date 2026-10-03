// Minimal <math.h> for wasm32-freestanding translate-c: webgpu.h only needs NAN.
#ifndef WGZ_WASM_MATH_H
#define WGZ_WASM_MATH_H
#define NAN (__builtin_nanf(""))
#define INFINITY (__builtin_inff())
#endif
