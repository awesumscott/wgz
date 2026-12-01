// expect: reject 3:20 entry point functions cannot be the target of a function call
@fragment fn a() { }
@fragment fn b() { a(); }
