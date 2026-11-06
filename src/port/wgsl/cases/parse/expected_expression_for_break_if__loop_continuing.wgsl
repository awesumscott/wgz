// expect: reject 2:30 expected expression for `break-if`
fn f() { loop { continuing { break if ; } } }