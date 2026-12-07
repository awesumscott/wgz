Texture2D<float4> image : register(t0);
SamplerState linear_sampler : register(s0);

float4 main(float4 position : SV_Position, float2 uv : LOC0) : SV_Target0 {
	return image.Sample(linear_sampler, uv) * 0.5;
}
