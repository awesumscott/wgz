// Out-of-bounds reads through a CBV and through raw SRV and UAV buffer views (docs/design/d3d12-backend.md, "Binding model"),
// measured by d3d12/binding_tests.zig. Each view is smaller than its buffer, whose bytes past the view are not zero; rows[0].x is
// 40. Built with the pinned DXC: dxc -T cs_6_0 -E main oob.hlsl -Fo oob.dxil
cbuffer C : register(b0, space0) { uint4 rows[16]; };
ByteAddressBuffer s : register(t1, space0);
RWByteAddressBuffer u : register(u2, space0);
RWByteAddressBuffer o : register(u3, space0);

[numthreads(1, 1, 1)]
void main() {
    uint i = rows[0].x;
    o.Store(0, rows[i].y);
    o.Store(4, s.Load(i * 16));
    o.Store(8, u.Load(i * 16));
    o.Store(12, rows[1].y);
    o.Store(16, s.Load(4));
    o.Store(20, u.Load(4));
}
