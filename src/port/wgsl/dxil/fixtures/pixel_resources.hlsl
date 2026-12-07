cbuffer U : register(b0, space0) { float4 color; float2x2 m; };
cbuffer D : register(b0, space8) { uint first_vertex; uint first_instance; };
ByteAddressBuffer ro : register(t1, space0);
RWByteAddressBuffer rw : register(u2, space0);
Texture2D<float4> t : register(t0, space1);
Texture2D<uint4> ti : register(t3, space1);
SamplerState s : register(s1, space1);
RWTexture2D<float4> w : register(u3, space0);
RWTexture2D<uint> r : register(u4, space0);
float4 main(float2 uv : LOC0) : SV_Target0 {
	float4 a = t.Sample(s, uv);
	float4 b = t.Sample(s, uv, int2(1,-1));
	float4 c = t.SampleLevel(s, uv, 2.0, int2(0,1));
	float4 d = t.Load(int3(1,2,0));
	uint4 e = ti.Load(int3(1,2,1));
	uint f = r.Load(int2(3,4));
	uint W, H, L; t.GetDimensions(1, W, H, L);
	uint W2, H2; w.GetDimensions(W2, H2);
	uint n; ro.GetDimensions(n);
	w[int2(W,H2)] = a + b + c + d + color + m[1].xyxy;
	r[uint2(1,1)] = e.x + f + ro.Load(n - 4) + asuint(ro.Load<float>(8)) + first_vertex;
	rw.Store(0, n);
	rw.Store2(8, uint2(n, f));
	return a;
}
