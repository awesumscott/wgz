struct Out {
	float4 color : SV_Target0;
	float depth : SV_Depth;
	uint mask : SV_Coverage;
};

Out main(float4 p : SV_Position, float2 uv : LOC0, nointerpolation uint id : LOC1, noperspective centroid float w : LOC2, bool front : SV_IsFrontFace, uint si : SV_SampleIndex, uint cov : SV_Coverage) {
	Out o;
	o.color = float4(uv, id, w) + p;
	o.depth = front ? 0.5 : 0.0;
	o.mask = cov + si;
	if (w > 3.0) discard;
	o.color.x += fwidth(w) + ddx(w);
	return o;
}
