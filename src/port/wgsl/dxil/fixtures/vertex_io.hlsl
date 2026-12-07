struct Out {
	float4 position : SV_Position;
	float2 uv : LOC0;
	nointerpolation uint id : LOC1;
	noperspective centroid float w : LOC2;
};

Out main(float3 pos : LOC0, float2 uv : LOC1, uint vi : SV_VertexID, uint ii : SV_InstanceID, float4 extra : LOC2) {
	Out o;
	o.position = float4(pos, 1.0) + extra;
	o.uv = uv;
	o.id = vi + ii;
	o.w = 1.0;
	return o;
}
