// expect: accept
// naga: reject  the oracle device lacks the 16-bit norm storage capability
requires texture_formats_tier1;
@group(0) @binding(0) var a: texture_storage_2d<r16unorm, write>;
@group(0) @binding(1) var b: texture_storage_2d<r16snorm, read>;
@group(0) @binding(2) var c: texture_storage_2d<rg16unorm, read_write>;
@group(0) @binding(3) var d: texture_storage_2d<rg16snorm, write>;
@group(0) @binding(4) var e: texture_storage_2d<rgba16unorm, write>;
@group(0) @binding(5) var f: texture_storage_2d<rgba16snorm, read>;
@compute @workgroup_size(1) fn main() {
    textureStore(a, vec2i(0), vec4f(0.5));
    let x = textureLoad(b, vec2i(0));
    textureStore(c, vec2i(0), textureLoad(c, vec2i(0)));
    textureStore(d, vec2i(0), vec4f(-0.5));
    textureStore(e, vec2i(0), vec4f(1.0));
    textureStore(d, vec2i(1), x + textureLoad(f, vec2i(0)));
}
