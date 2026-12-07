struct Out {
	float4 position : SV_Position;
	float3 color : LOC0;
};

Out main(uint vertex : SV_VertexID) {
	Out o;
	float x = float(vertex & 1u) * 2.0 - 1.0;
	float y = float(vertex >> 1u) * 2.0 - 1.0;
	o.position = float4(x, y, 0.0, 1.0);
	o.color = float3(x, y, 0.5);
	return o;
}
