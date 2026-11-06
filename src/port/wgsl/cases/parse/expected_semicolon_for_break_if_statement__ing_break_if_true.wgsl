// expect: reject 2:44 expected ';' for `break-if` statement
fn f() { loop { continuing { break if true } } }