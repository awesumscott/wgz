import { test } from 'node:test';
import assert from 'node:assert/strict';
import { hasFeature, immediates, immediatesAvailable, requiredFeatures, wgzFeatures, WGZ_FEATURE_BASE } from '../wgz.js';

const timestampQuery = 9;
const shaderF16 = 11;
const bindingArrays = WGZ_FEATURE_BASE + 4;
const adapter = { features: new Set(['timestamp-query']) };

test('immediates is the browser\'s WGSL language feature immediate_address_space', () => {
	assert.equal(immediates, WGZ_FEATURE_BASE);
	assert.equal(wgzFeatures.get(immediates), immediatesAvailable);
	const saved = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
	try {
		for (const [names, want] of [[['immediate_address_space'], true], [['readonly_and_readwrite_storage_textures'], false]]) {
			Object.defineProperty(globalThis, 'navigator', { value: { gpu: { wgslLanguageFeatures: new Set(names) } }, configurable: true });
			assert.equal(hasFeature(adapter, immediates), want);
		}
		Object.defineProperty(globalThis, 'navigator', { value: {}, configurable: true });
		assert.equal(hasFeature(adapter, immediates), false);
	} finally {
		if (saved) Object.defineProperty(globalThis, 'navigator', saved);
		else delete globalThis.navigator;
	}
});

test('a webgpu.h feature is answered from the browser object by its name', () => {
	assert.equal(hasFeature(adapter, timestampQuery), true);
	assert.equal(hasFeature(adapter, shaderF16), false);
	assert.equal(hasFeature(adapter, 0xbeef), false);
});

test('a wgz feature is answered by its test, and false without one', () => {
	assert.equal(hasFeature(adapter, bindingArrays), false);
	wgzFeatures.set(immediates, () => true);
	try {
		assert.equal(hasFeature(adapter, immediates), true);
	} finally {
		wgzFeatures.delete(immediates);
	}
	assert.equal(hasFeature(adapter, immediates), false);
	wgzFeatures.set(immediates, immediatesAvailable);
});

test('required features become browser names, wgz ones need none, and the first one lacking is missing', () => {
	assert.deepEqual(requiredFeatures(adapter, [timestampQuery]), { names: ['timestamp-query'], missing: null });
	assert.deepEqual(requiredFeatures(adapter, [timestampQuery, bindingArrays]).missing, bindingArrays);
	assert.deepEqual(requiredFeatures(adapter, [0xbeef]).missing, 0xbeef);
	wgzFeatures.set(immediates, () => true);
	try {
		assert.deepEqual(requiredFeatures(adapter, [immediates, timestampQuery]), { names: ['timestamp-query'], missing: null });
	} finally {
		wgzFeatures.set(immediates, immediatesAvailable);
	}
});
