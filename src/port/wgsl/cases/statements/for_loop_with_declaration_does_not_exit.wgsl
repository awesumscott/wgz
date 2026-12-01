// expect: reject 3:10 for-loop does not exit
// naga: accept
fn f() { for (let i = 0; ; ) { } }
