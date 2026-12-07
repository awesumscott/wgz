import { test } from 'node:test';
import assert from 'node:assert/strict';
import { hasFeature, requiredFeatures, wgzFeatures, WGZ_FEATURE_BASE } from '../wgz.js';

const timestampQuery = 9;
const shaderF16 = 11;
const immediates = WGZ_FEATURE_BASE;
const bindingArrays = WGZ_FEATURE_BASE + 4;
const adapter = { features: new Set(['timestamp-query']) };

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
});

test('required features become browser names, wgz ones need none, and the first one lacking is missing', () => {
	assert.deepEqual(requiredFeatures(adapter, [timestampQuery]), { names: ['timestamp-query'], missing: null });
	assert.deepEqual(requiredFeatures(adapter, [timestampQuery, bindingArrays]).missing, bindingArrays);
	assert.deepEqual(requiredFeatures(adapter, [0xbeef]).missing, 0xbeef);
	wgzFeatures.set(immediates, () => true);
	try {
		assert.deepEqual(requiredFeatures(adapter, [immediates, timestampQuery]), { names: ['timestamp-query'], missing: null });
	} finally {
		wgzFeatures.delete(immediates);
	}
});
