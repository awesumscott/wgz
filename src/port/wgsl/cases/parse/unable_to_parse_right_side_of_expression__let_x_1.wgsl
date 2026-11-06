// expect: reject 3:17 unable to parse right side of + expression
fn f() {
    let x = 1 + ;
}
