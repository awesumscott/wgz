// expect: accept
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`; no leg gives naga this text (the port compiles it)
requires immediate_address_space;
struct Job {
  src: u32,
  dst: u32,
  count: u32,
  stride: u32,
  kind: u32,
  first_instance: u32,
  limit: u32,
  constants: u32,
  count_src: u32,
  count_dst: u32,
}
var<immediate> job: Job;
@group(0) @binding(0) var<storage, read_write> data: array<u32>;

fn put(at: u32, values: array<u32, 5>, n: u32) {
  for (var k = 0u; k < n; k++) { data[at + k] = values[k]; }
}

@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (job.count_src != 0xffffffffu && i == 0u) { data[job.count_dst] = min(data[job.count_src], job.count); }
  if (i >= job.count) { return; }
  let at = job.src + i * job.stride;
  var a = array<u32, 5>(data[at], data[at + 1u], data[at + 2u], 0u, 0u);
  var words = 3u;
  var lead = array<u32, 5>(0u, 0u, 0u, 0u, 0u);
  if (job.kind == 0u) {
    a[3] = data[at + 3u];
    words = 4u;
    if (job.first_instance == 0u && a[3] != 0u) {
      a[1] = 0u;
      a[3] = 0u;
    }
    lead = array<u32, 5>(a[2], a[3], 0u, 0u, 0u);
  } else if (job.kind == 1u) {
    a[3] = data[at + 3u];
    a[4] = data[at + 4u];
    words = 5u;
    let outside = a[0] > job.limit || a[2] > job.limit - a[0];
    if ((job.first_instance == 0u && a[4] != 0u) || outside) {
      a[0] = 0u;
      a[1] = 0u;
    }
    if (job.first_instance == 0u) { a[4] = 0u; }
    lead = array<u32, 5>(a[3], a[4], 0u, 0u, 0u);
  } else {
    if (a[0] > job.limit || a[1] > job.limit || a[2] > job.limit) {
      a = array<u32, 5>(0u, 0u, 0u, 0u, 0u);
    }
    lead = a;
  }
  let out = job.dst + i * (job.constants + words);
  put(out, lead, job.constants);
  put(out + job.constants, a, words);
}
