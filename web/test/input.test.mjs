import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { KEY_CODES, keyChar, keyOrdinal, packMods, isTextCodepoint, textCodepoints, shouldPreventDefault, wheelFromDom, caretCssRect, focusStep, tagToCode, preeditCursor, makeTextInput } from '../wgz.js';

const mods = (o = {}, caps = false) => ({ shiftKey: false, ctrlKey: false, altKey: false, metaKey: false, getModifierState: (n) => n === 'CapsLock' && caps, ...o });

test('KEY_CODES matches the Zig input.Key enum (names printed by tools/key_names.zig)', (t) => {
	const path = process.env.WGZ_KEY_NAMES;
	if (!path) return t.skip('run through `zig build web-test`, which prints the Zig key names and passes WGZ_KEY_NAMES');
	const names = readFileSync(path, 'utf8').split('\n').filter(Boolean);
	assert.equal(KEY_CODES.length, names.length, 'JS table and Zig enum have different lengths');
	assert.equal(KEY_CODES[0], '');
	assert.equal(names[0], 'unidentified');
	for (let i = 1; i < names.length; i++) assert.equal(KEY_CODES[i], tagToCode(names[i]), `ordinal ${i} (${names[i]})`);
});

test('tagToCode converts snake_case tags to DOM codes', () => {
	assert.equal(tagToCode('a'), 'KeyA');
	assert.equal(tagToCode('digit0'), 'Digit0');
	assert.equal(tagToCode('f12'), 'F12');
	assert.equal(tagToCode('bracket_left'), 'BracketLeft');
	assert.equal(tagToCode('numpad_enter'), 'NumpadEnter');
	assert.equal(tagToCode('numpad0'), 'Numpad0');
	assert.equal(tagToCode('enter'), 'Enter');
});

test('KEY_CODES has no duplicates and keyOrdinal inverts it', () => {
	assert.equal(new Set(KEY_CODES).size, KEY_CODES.length);
	KEY_CODES.forEach((c, i) => { if (i) assert.equal(keyOrdinal(c), i); });
	assert.equal(keyOrdinal('KeyA'), KEY_CODES.indexOf('KeyA'));
	assert.equal(keyOrdinal('NumpadEnter'), KEY_CODES.indexOf('NumpadEnter'));
});

test('keyOrdinal: unknown, empty and Unidentified codes are 0; Firefox OS* names alias Meta*', () => {
	assert.equal(keyOrdinal(''), 0);
	assert.equal(keyOrdinal('Unidentified'), 0);
	assert.equal(keyOrdinal('LaunchMail'), 0);
	assert.equal(keyOrdinal(undefined), 0);
	assert.equal(keyOrdinal('OSLeft'), keyOrdinal('MetaLeft'));
	assert.equal(keyOrdinal('OSRight'), keyOrdinal('MetaRight'));
	assert.notEqual(keyOrdinal('MetaLeft'), 0);
});

test('packMods uses the Mods bit layout (shift 1, ctrl 2, alt 4, super 8, caps 16)', () => {
	assert.equal(packMods(mods()), 0);
	assert.equal(packMods(mods({ shiftKey: true })), 1);
	assert.equal(packMods(mods({ ctrlKey: true })), 2);
	assert.equal(packMods(mods({ altKey: true })), 4);
	assert.equal(packMods(mods({ metaKey: true })), 8);
	assert.equal(packMods(mods({}, true)), 16);
	assert.equal(packMods(mods({ shiftKey: true, ctrlKey: true, altKey: true, metaKey: true }, true)), 31);
});

test('keyChar: one scalar for a printable key, 0 for names, dead keys, controls and several characters', () => {
	assert.equal(keyChar('a'), 0x61);
	assert.equal(keyChar('A'), 0x41);
	assert.equal(keyChar('!'), 0x21);
	assert.equal(keyChar(' '), 0x20);
	assert.equal(keyChar('\u00e9'), 0xe9);
	assert.equal(keyChar('\u20ac'), 0x20ac);
	assert.equal(keyChar('\u{1F600}'), 0x1f600);
	for (const name of ['Enter', 'Tab', 'Backspace', 'ArrowLeft', 'F1', 'Shift', 'Control', 'Dead', 'Process', 'Unidentified', 'Escape', 'ab', '\u{1F600}a', 'e\u0301']) assert.equal(keyChar(name), 0, name);
	for (const bad of ['', '\x03', '\r', '\x7f', '\ud83d', undefined, null, 65]) assert.equal(keyChar(bad), 0, String(bad));
});

test('isTextCodepoint rejects controls, C1, surrogates and out-of-range values', () => {
	for (const c of [0, 8, 9, 10, 13, 0x1b, 0x1f, 0x7f, 0x80, 0x9f, 0xd800, 0xdfff, 0x110000]) assert.equal(isTextCodepoint(c), false, c.toString(16));
	for (const c of [0x20, 0x41, 0x7e, 0xa0, 0xe9, 0x4e2d, 0xe000, 0x1f600, 0x10ffff]) assert.equal(isTextCodepoint(c), true, c.toString(16));
});

test('textCodepoints splits by codepoint, keeps astral characters whole, drops controls and lone surrogates', () => {
	assert.deepEqual(textCodepoints(''), []);
	assert.deepEqual(textCodepoints('hi'), [0x68, 0x69]);
	assert.deepEqual(textCodepoints('a\u{1F600}b'), [0x61, 0x1f600, 0x62]);
	assert.deepEqual(textCodepoints('a\nb\t\x7f\x85c'), [0x61, 0x62, 0x63]);
	assert.deepEqual(textCodepoints('x\ud83dy'), [0x78, 0x79]);
	assert.deepEqual(textCodepoints('x\ude00y'), [0x78, 0x79]);
	assert.deepEqual(textCodepoints('中文'), [0x4e2d, 0x6587]);
	assert.deepEqual(textCodepoints(null), []);
	assert.deepEqual(textCodepoints(undefined), []);
});

test('shouldPreventDefault covers the keys the page would act on, never browser shortcuts', () => {
	const ev = (code, o = {}) => ({ code, ctrlKey: false, metaKey: false, isComposing: false, keyCode: 0, ...o });
	for (const c of ['Space', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Tab', 'Backspace', 'PageUp', 'PageDown', 'Home', 'End', 'F1', 'F3', 'F4', 'F6', 'F10', 'F11']) {
		assert.equal(shouldPreventDefault(ev(c), false), true, c);
	}
	for (const c of ['F5', 'F12', 'KeyA', 'Enter', 'Digit1', 'Escape', 'ShiftLeft']) assert.equal(shouldPreventDefault(ev(c), false), false, c);
	// Ctrl/Cmd combinations are browser shortcuts (reload, zoom, tab switching, ...).
	assert.equal(shouldPreventDefault(ev('ArrowLeft', { ctrlKey: true }), false), false);
	assert.equal(shouldPreventDefault(ev('Space', { metaKey: true }), false), false);
	assert.equal(shouldPreventDefault(ev('F1', { ctrlKey: true }), false), false);
	// In the text-input textarea Space must still type a space, and nothing is cancelled mid-composition.
	assert.equal(shouldPreventDefault(ev('Space'), true), false);
	assert.equal(shouldPreventDefault(ev('ArrowLeft'), true), true);
	assert.equal(shouldPreventDefault(ev('ArrowLeft', { isComposing: true }), true), false);
	assert.equal(shouldPreventDefault(ev('ArrowLeft', { keyCode: 229 }), true), false);
	assert.equal(shouldPreventDefault(ev('ArrowLeft', { isComposing: true }), false), false);
});

test('caretCssRect maps physical canvas pixels to viewport CSS pixels through the canvas client rect', () => {
	// 2x device pixel ratio: canvas 800x400 backing store shown in a 400x200 CSS box at (10, 30).
	const client = { left: 10, top: 30, width: 400, height: 200 };
	assert.deepEqual(caretCssRect({ x: 100, y: 60, width: 4, height: 32 }, client, 800, 400), { left: 60, top: 60, width: 2, height: 16 });
	// A canvas CSS-stretched non-uniformly still maps each axis by its own ratio.
	assert.deepEqual(caretCssRect({ x: 10, y: 10, width: 10, height: 10 }, { left: 0, top: 0, width: 200, height: 100 }, 100, 100), { left: 20, top: 10, width: 20, height: 10 });
	// Degenerate sizes and an empty canvas do not produce NaN.
	assert.deepEqual(caretCssRect({ x: 5, y: 5, width: 0, height: 0 }, client, 800, 400), { left: 12.5, top: 32.5, width: 1, height: 1 });
	assert.deepEqual(caretCssRect({ x: 5, y: 5, width: 1, height: 1 }, client, 0, 0), { left: 15, top: 35, width: 1, height: 1 });
});

test('focusStep reports canvas+textarea focus without a blur/focus pair when focus moves between them', () => {
	// gain
	assert.deepEqual(focusStep(false, 'focusin', false), { focused: true, emit: true });
	// already focused: moving canvas -> textarea fires focusin again
	assert.deepEqual(focusStep(true, 'focusin', false), { focused: true, emit: false });
	// focusout to one of ours: nothing
	assert.deepEqual(focusStep(true, 'focusout', true), { focused: true, emit: false });
	// focusout to elsewhere / the window blurring
	assert.deepEqual(focusStep(true, 'focusout', false), { focused: false, emit: true });
	// stray focusout while unfocused
	assert.deepEqual(focusStep(false, 'focusout', false), { focused: false, emit: false });
});

test('preeditCursor maps the selection to UTF-8 byte offsets, or none when unavailable', () => {
	const NONE = 0xffffffff;
	assert.deepEqual(preeditCursor('にほ', 1, 1), [3, 3]);
	assert.deepEqual(preeditCursor('a\u{1F600}b', 1, 3), [1, 5]);
	assert.deepEqual(preeditCursor('abc', 0, 99), [0, 3]);
	assert.deepEqual(preeditCursor('abc', -4, 1), [0, 1]);
	assert.deepEqual(preeditCursor('abc', null, 1), [NONE, NONE]);
	assert.deepEqual(preeditCursor('abc', undefined, undefined), [NONE, NONE]);
	assert.deepEqual(preeditCursor('abc', NaN, 1), [NONE, NONE]);
});

/** A just-enough DOM for makeTextInput: a canvas, a document that creates one textarea, and manual event dispatch. */
function fakeDom() {
	const handlers = {};
	const ta = {
		value: '', selectionStart: 0, selectionEnd: 0, style: {}, attrs: {},
		setAttribute() {}, focus() { doc.activeElement = ta; }, remove() {},
		addEventListener(t, f) { handlers[t] = f; },
		removeEventListener(t) { delete handlers[t]; },
	};
	const doc = { activeElement: null, createElement: () => ta };
	const canvas = {
		ownerDocument: doc, width: 100, height: 100,
		insertAdjacentElement() {}, getBoundingClientRect: () => ({ left: 0, top: 0, width: 100, height: 100 }),
		focus() { doc.activeElement = canvas; },
	};
	// Browsers fire `compositionstart` once, then `input` (isComposing) after each change, then `compositionend`.
	let open = false;
	const compose = (value, selStart, selEnd) => {
		if (!open) handlers.compositionstart({});
		open = true;
		ta.value = value; ta.selectionStart = selStart; ta.selectionEnd = selEnd;
		handlers.input({ isComposing: true });
	};
	const end = (finalValue) => { open = false; ta.value = finalValue; handlers.compositionend({}); };
	// Plain typing: the textarea gains `text` and fires a non-composing `input`.
	const type = (text) => { ta.value += text; handlers.input({ isComposing: false }); };
	// Chromium ends a composition silently when the page sets the value: no `compositionend` follows.
	const dropComposition = () => { open = false; };
	return { canvas, doc, ta, compose, end, type, dropComposition };
}

test('makeTextInput with the preedit opt-in: updates, then an empty preedit before the commit', () => {
	const { canvas, compose, end } = fakeDom();
	const log = [];
	const t = makeTextInput(canvas, (cp) => log.push(['text', cp]), (s, a, b) => log.push(['preedit', s, a, b]));
	t.set(true, { x: 0, y: 0, width: 2, height: 10 });
	compose('に', 1, 1);
	compose('にほ', 2, 2);
	end('日本');
	assert.deepEqual(log, [
		['preedit', 'に', 3, 3], ['preedit', 'にほ', 6, 6],
		['preedit', '', 0xffffffff, 0xffffffff],
		['text', 0x65e5], ['text', 0x672c],
	]);
});

test('makeTextInput: a cancelled composition ends with one empty preedit and no text', () => {
	const { canvas, ta, compose, end } = fakeDom();
	const log = [];
	const t = makeTextInput(canvas, (cp) => log.push(['text', cp]), (s) => log.push(['preedit', s]));
	t.set(true, { x: 0, y: 0, width: 2, height: 10 });
	compose('に', 1, 1);
	ta.value = '';
	compose('', 0, 0); // Escape: the browser empties the composition, then ends it
	end('');
	assert.deepEqual(log, [['preedit', 'に'], ['preedit', '']]);
});

test('makeTextInput: turning text input off mid-composition clears the preedit', () => {
	const { canvas, compose } = fakeDom();
	const log = [];
	const t = makeTextInput(canvas, () => {}, (s) => log.push(s));
	t.set(true, { x: 0, y: 0, width: 2, height: 10 });
	compose('に', 1, 1);
	t.set(false, { x: 0, y: 0, width: 0, height: 0 });
	assert.deepEqual(log, ['に', '']);
});

test('makeTextInput without the opt-in: composition delivers nothing but the commit', () => {
	const { canvas, compose, end } = fakeDom();
	const log = [];
	const t = makeTextInput(canvas, (cp) => log.push(cp));
	t.set(true, { x: 0, y: 0, width: 2, height: 10 });
	compose('に', 1, 1);
	end('日');
	assert.deepEqual(log, [0x65e5]);
});

test('makeTextInput cancel: mid-composition one empty preedit and no text; text input, focus and typing go on', () => {
	const { canvas, doc, ta, compose, end, type, dropComposition } = fakeDom();
	const log = [];
	const t = makeTextInput(canvas, (cp) => log.push(['text', cp]), (s) => log.push(['preedit', s]));
	t.set(true, { x: 0, y: 0, width: 2, height: 10 });
	compose('に', 1, 1);
	t.cancel();
	assert.deepEqual(log, [['preedit', 'に'], ['preedit', '']]);
	assert.equal(ta.value, '');
	assert.equal(t.isOn(), true);
	assert.equal(doc.activeElement, ta);
	dropComposition(); // as Chromium does: no compositionend for it
	type('x');
	compose('ね', 1, 1);
	end('ね');
	assert.deepEqual(log.slice(2), [['text', 0x78], ['preedit', 'ね'], ['preedit', ''], ['text', 0x306d]]);
});

test('makeTextInput cancel: a compositionend that still comes for the cancelled composition is swallowed', () => {
	const { canvas, compose, end } = fakeDom();
	const log = [];
	const t = makeTextInput(canvas, (cp) => log.push(['text', cp]), (s) => log.push(['preedit', s]));
	t.set(true, { x: 0, y: 0, width: 2, height: 10 });
	compose('に', 1, 1);
	t.cancel();
	compose('に', 1, 1); // the browser's last word on it, before it ends
	end('に');
	assert.deepEqual(log, [['preedit', 'に'], ['preedit', '']]);
	// The next composition is delivered.
	compose('ね', 1, 1);
	end('ね');
	assert.deepEqual(log.slice(2), [['preedit', 'ね'], ['preedit', ''], ['text', 0x306d]]);
});

test('makeTextInput cancel: nothing with text input off or no composition, and no preedit without the opt-in', () => {
	{
		const { canvas, ta } = fakeDom();
		const log = [];
		const t = makeTextInput(canvas, (cp) => log.push(cp), (s) => log.push(s));
		ta.value = 'z';
		t.cancel(); // off
		assert.deepEqual(log, []);
		t.set(true, { x: 0, y: 0, width: 2, height: 10 });
		t.cancel(); // on, nothing composing
		assert.deepEqual(log, []);
	}
	{
		const { canvas, compose, end } = fakeDom();
		const log = [];
		const t = makeTextInput(canvas, (cp) => log.push(cp));
		t.set(true, { x: 0, y: 0, width: 2, height: 10 });
		compose('に', 1, 1);
		t.cancel();
		end('に');
		assert.deepEqual(log, []);
	}
});

test('wheelFromDom: line and page modes are whole notches, pixel mode is smooth; the Win32 sign (dy negated)', () => {
	assert.deepEqual(wheelFromDom({ deltaMode: 1, deltaX: 0, deltaY: -3 }), { dx: 0, dy: 1, unit: 0 });
	assert.deepEqual(wheelFromDom({ deltaMode: 1, deltaX: 6, deltaY: 3 }), { dx: 2, dy: -1, unit: 0 });
	assert.deepEqual(wheelFromDom({ deltaMode: 2, deltaX: 0, deltaY: 1 }), { dx: 0, dy: -1, unit: 0 });
	assert.deepEqual(wheelFromDom({ deltaMode: 0, deltaX: 0, deltaY: 100 }), { dx: 0, dy: -1, unit: 1 });
	assert.deepEqual(wheelFromDom({ deltaMode: 0, deltaX: 25, deltaY: -5 }), { dx: 0.25, dy: 0.05, unit: 1 });
});

test('wheelFromDom: an unknown deltaMode is read as pixels', () => {
	assert.deepEqual(wheelFromDom({ deltaMode: 7, deltaX: 0, deltaY: 100 }), { dx: 0, dy: -1, unit: 1 });
});
