// expect: reject 3:10 entry point functions cannot be the target of a function call
@fragment fn a() { }
fn f() { a(); }
