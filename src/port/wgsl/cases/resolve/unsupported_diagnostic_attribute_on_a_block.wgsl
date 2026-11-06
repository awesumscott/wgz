// expect: unsupported diagnostic
// naga: reject  naga does not take a diagnostic attribute on a function body
fn f() @diagnostic(off, derivative_uniformity) {}
