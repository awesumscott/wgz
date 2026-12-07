// expect: accept
// The barriers, and workgroupUniformLoad as a load between two workgroup barriers, through `&` and a pointer `let`.
// global w = (1u, 2u, 3u, 4u)
// run publish(9u) = 13u ; w = (1u, 2u, 3u, 9u)
// run pick(2u) = 3u
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
var<workgroup> w: array<u32, 4>;
fn publish(v: u32) -> u32 {
	w[3] = v;
	workgroupBarrier();
	storageBarrier();
	textureBarrier();
	return workgroupUniformLoad(&w[3]) + w[0] + w[2];
}
fn pick(i: u32) -> u32 {
	let p = &w[i];
	return workgroupUniformLoad(p);
}
@compute @workgroup_size(4) fn cs(@builtin(workgroup_id) g: vec3u) {
	out[g.x] = publish(g.x) + pick(g.y);
}
