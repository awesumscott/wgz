groupshared uint w[4];
groupshared float s;

[numthreads(4, 2, 1)]
void main(uint3 t : SV_DispatchThreadID, uint3 g : SV_GroupID, uint3 l : SV_GroupThreadID, uint i : SV_GroupIndex) {
	w[i] = t.x + g.y + l.z;
	s = 1.0;
	GroupMemoryBarrierWithGroupSync();
	w[0] += (uint)s;
}
