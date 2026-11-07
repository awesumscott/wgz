// expect: reject 3:2 '@id' is not valid for functions
// naga: accept naga ignores the pipeline-overridable id on a function
@id(0) fn f() {}
