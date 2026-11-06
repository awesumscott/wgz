// expect: reject 3:11 expected expression, found '--'
// tint: accept  Tint reads --x as two negations; naga rejects it
const x = --1;
