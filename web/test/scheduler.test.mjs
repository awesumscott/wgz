import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createFrameScheduler, FRAME_RENDER, FRAME_IDLE, FRAME_POLL } from '../wgz.js';

/** A fake requestAnimationFrame: callbacks queue up and `flush` runs the ones pending right now (frames scheduled during it wait for the next flush). */
function fakeRaf() {
	let next = 1, now = 0;
	const q = new Map();
	return {
		raf: (cb) => { q.set(next, cb); return next++; },
		caf: (id) => { q.delete(id); },
		pending: () => q.size,
		flush() {
			const cbs = [...q.values()];
			q.clear();
			now += 16;
			for (const cb of cbs) cb(now);
		},
	};
}

/** A scheduler whose frames answer from `answers` (the last answer repeats), recording the timestamps it ran at. */
function setup(answers, hook) {
	const f = fakeRaf();
	const calls = [];
	let i = 0;
	const s = createFrameScheduler({
		raf: f.raf, caf: f.caf,
		run(ms) {
			calls.push(ms);
			if (hook) hook(s, calls.length);
			return answers[Math.min(i++, answers.length - 1)];
		},
	});
	return { f, s, calls };
}

test('the constants match TickResult in src/tick.zig (render 0, idle 1, poll 2)', () => {
	assert.deepEqual([FRAME_RENDER, FRAME_IDLE, FRAME_POLL], [0, 1, 2]);
});

test('start schedules one frame; render and poll answers keep scheduling', () => {
	const { f, s, calls } = setup([FRAME_RENDER, FRAME_POLL, FRAME_RENDER]);
	s.start();
	for (let i = 0; i < 5; i++) f.flush();
	assert.equal(calls.length, 5);
	assert.equal(f.pending(), 1);
});

test('an idle answer stops scheduling', () => {
	const { f, s, calls } = setup([FRAME_RENDER, FRAME_IDLE]);
	s.start();
	f.flush(); f.flush();
	assert.equal(f.pending(), 0);
	f.flush(); f.flush();
	assert.equal(calls.length, 2);
	assert.equal(s.isScheduled(), false);
});

test('a wake after idle restarts the loop, and the next frame carries a fresh timestamp', () => {
	const { f, s, calls } = setup([FRAME_IDLE]);
	s.start();
	f.flush();
	for (let i = 0; i < 10; i++) f.flush(); // idle spell: nothing runs but the fake clock advances
	s.wake();
	assert.equal(f.pending(), 1);
	f.flush();
	assert.equal(calls.length, 2);
	assert.ok(calls[1] - calls[0] > 100);
});

test('double wake schedules one frame', () => {
	const { f, s, calls } = setup([FRAME_IDLE]);
	s.start();
	f.flush();
	s.wake(); s.wake(); s.wake();
	assert.equal(f.pending(), 1);
	f.flush();
	assert.equal(calls.length, 2);
	assert.equal(f.pending(), 0);
});

test('a wake while a frame is already scheduled adds nothing', () => {
	const { f, s } = setup([FRAME_RENDER]);
	s.start();
	s.wake();
	assert.equal(f.pending(), 1);
});

test('a wake during the frame that answers idle still schedules one more frame', () => {
	const { f, s, calls } = setup([FRAME_IDLE], (sched, n) => { if (n === 1) { sched.wake(); sched.wake(); } });
	s.start();
	f.flush();
	assert.equal(f.pending(), 1);
	f.flush();
	assert.equal(calls.length, 2);
	assert.equal(f.pending(), 0);
});

test('a wake during a rendering frame schedules exactly one next frame', () => {
	const { f, s } = setup([FRAME_RENDER], (sched) => sched.wake());
	s.start();
	f.flush();
	assert.equal(f.pending(), 1);
});

test('stop cancels the pending frame and ignores later wakes', () => {
	const { f, s, calls } = setup([FRAME_RENDER]);
	s.start();
	s.stop();
	assert.equal(f.pending(), 0);
	s.wake();
	f.flush();
	assert.equal(calls.length, 0);
});

test('stop inside a frame (a trap) ends the loop even when the frame answers render or a wake came', () => {
	const { f, s, calls } = setup([FRAME_RENDER], (sched) => { sched.wake(); sched.stop(); });
	s.start();
	f.flush();
	assert.equal(f.pending(), 0);
	f.flush();
	assert.equal(calls.length, 1);
});

test('manual mode never schedules: start and wake are no-ops', () => {
	const f = fakeRaf();
	const s = createFrameScheduler({ raf: f.raf, caf: f.caf, run: () => assert.fail('ran'), manual: true });
	s.start(); s.wake();
	assert.equal(f.pending(), 0);
	f.flush();
});

test('start twice does not double-schedule', () => {
	const { f, s } = setup([FRAME_RENDER]);
	s.start(); s.start();
	assert.equal(f.pending(), 1);
});
