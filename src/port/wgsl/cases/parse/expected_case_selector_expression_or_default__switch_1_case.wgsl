// expect: reject 2:26 expected case selector expression or `default`
fn f() { switch 1 { case {} } }