// expect: reject 5:7 cannot initialize 'let' of type 'vec4<i32>' with value of type 'vec4<u32>'
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a: vec4<u32> = subgroupBallot(true);
  let b: vec4<i32> = subgroupBallot(true);
}
