import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mergeImports, makeImportContext } from '../wgz.js';

test('no imports option returns the wgz imports unchanged', () => {
	const w = { a() {} };
	const { ctx } = makeImportContext();
	assert.equal(mergeImports(w, undefined, ctx), w);
});

test('app imports are merged next to wgz imports without mutating them', () => {
	const w = { a() {} };
	const app = () => ({ b() {} });
	const { ctx } = makeImportContext();
	const m = mergeImports(w, app, ctx);
	assert.equal(m.a, w.a);
	assert.equal(typeof m.b, 'function');
	assert.equal('b' in w, false);
});

test('the imports function receives the context', () => {
	const { ctx } = makeImportContext();
	let seen;
	mergeImports({}, (c) => { seen = c; return {}; }, ctx);
	assert.equal(seen, ctx);
});

test('a name colliding with a wgz import throws and names it', () => {
	const w = { wgpuA() {}, wgpuB() {}, ok() {} };
	const { ctx } = makeImportContext();
	assert.throws(() => mergeImports(w, () => ({ wgpuA() {}, wgpuB() {}, fine() {} }), ctx), (e) => {
		assert.match(e.message, /wgpuA/);
		assert.match(e.message, /wgpuB/);
		assert.doesNotMatch(e.message, /fine/);
		return true;
	});
});

test('a non-function value throws and names it', () => {
	const { ctx } = makeImportContext();
	assert.throws(() => mergeImports({}, () => ({ n: 3 }), ctx), /must be functions, not: n$/);
});

test('imports must be a function returning an object', () => {
	const { ctx } = makeImportContext();
	assert.throws(() => mergeImports({}, {}, ctx), /imports.*function/);
	assert.throws(() => mergeImports({}, () => null, ctx), /object/);
});

test('ctx accessors throw before instantiation and work after bind', () => {
	const { ctx, bind } = makeImportContext();
	assert.throws(() => ctx.memory(), /not instantiated/);
	assert.throws(() => ctx.instance(), /not instantiated/);
	const memory = new WebAssembly.Memory({ initial: 1 });
	const instance = { exports: { memory } };
	bind(instance);
	assert.equal(ctx.memory(), memory);
	assert.equal(ctx.instance(), instance);
});
