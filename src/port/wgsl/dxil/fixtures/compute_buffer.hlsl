RWByteAddressBuffer output : register(u0, space1);

[numthreads(64, 1, 1)]
void main(uint3 id : SV_DispatchThreadID) {
	output.Store(id.x * 4, id.x * id.x);
}
