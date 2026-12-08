// expect: reject 4:31 no matching overload for 'operator ! (f16)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f16) -> bool { return !x; }
