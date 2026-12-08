// expect: accept

fn subgroupAdd(x: u32) -> u32 { return x; }
@compute @workgroup_size(1) fn main() {
  let a = subgroupAdd(1u);
}
