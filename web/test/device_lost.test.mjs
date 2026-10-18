import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Host } from '../wgz.js';

/** Watches a fake device whose `lost` resolves with `info`, returning every [level, msg] the host logged. */
async function watchLost(info) {
	const logs = [];
	const h = new Host((level, msg) => logs.push([level, msg]));
	const device = { addEventListener() {}, lost: Promise.resolve(info) };
	h.watchDevice(device, null);
	await device.lost;
	await new Promise((r) => setImmediate(r));
	return logs;
}

test('a device lost with reason destroyed logs at debug level (3), not as an error', async () => {
	const logs = await watchLost({ reason: 'destroyed', message: 'Device was destroyed.' });
	assert.equal(logs.length, 1);
	assert.equal(logs[0][0], 3);
	assert.match(logs[0][1], /destroyed/);
});

test('a device lost for any other reason still logs at error level (0)', async () => {
	for (const reason of ['unknown', undefined]) {
		const logs = await watchLost({ reason, message: 'GPU crashed' });
		assert.equal(logs.length, 1);
		assert.equal(logs[0][0], 0);
		assert.match(logs[0][1], /GPU crashed/);
	}
});
