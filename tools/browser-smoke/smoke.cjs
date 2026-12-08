// Headless-Chromium smoke of the web demo (`zig build web-smoke`, which builds `web-demo` first).
// Serves zig-out/web-demo itself (node:http, port 0), drives Chromium through Playwright and closes both on every exit path.
// Fails on any acid tile that reports FAILED or never reports, a timing check that does not report OK, any console error line (wgz ERROR-level logs included) and
// any pageerror; then runs the keyboard, text and focus input checks, once with `?keyboard=0` for the keyboard-off page.
// Exit 0 on pass or skip (no Playwright or Chromium: a message says so), 1 on a failed check, 2 on an exception.
// WGZ_PLAYWRIGHT: path of a playwright package (default: playwright-core from tools/browser-smoke/node_modules, `npm ci` there);
// WGZ_CHROMIUM: Chromium executable (default: the one playwright-core's pinned revision installs under ~/.cache/ms-playwright).
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

// The demo announces the acid tile list (`wgz.acid.scenes`, the same list the native tests run) as one
// `acid tiles: <scene>/<tile> ...` line, then every tile must log `acid <scene>/<tile>: OK`; a silent tile fails the run.
const acidTiles = (logs) => {
	const l = logs.find((x) => x.startsWith('acid tiles:'));
	return l ? l.slice('acid tiles:'.length).trim().split(/\s+/).filter(Boolean) : [];
};
const acidOk = (logs, tile) => logs.includes('acid ' + tile + ': OK');
const ROOT = path.resolve(__dirname, '../../zig-out/web-demo');
const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const skip = (why) => { console.log('web-smoke: SKIPPED, ' + why); process.exit(0); };

function loadChromium() {
	const spec = process.env.WGZ_PLAYWRIGHT || 'playwright-core';
	try { return require(spec).chromium; } catch (e) {
		if (e.code === 'MODULE_NOT_FOUND') skip(`${spec} not found (run \`npm ci\` in tools/browser-smoke or set WGZ_PLAYWRIGHT)`);
		throw e;
	}
}

function serve() {
	const server = http.createServer((req, res) => {
		const p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
		const file = path.join(ROOT, p === '/' ? 'index.html' : p);
		if (!file.startsWith(ROOT + path.sep) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
			res.writeHead(p === '/favicon.ico' ? 204 : 404).end();
			return;
		}
		res.writeHead(200, { 'content-type': MIME[path.extname(file)] || 'application/octet-stream' }).end(fs.readFileSync(file));
	});
	return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server)));
}

async function run(browser, base) {
	const results = [];
	const check = (name, ok, extra) => { results.push(ok); console.log((ok ? 'PASS ' : 'FAIL ') + name + (ok ? '' : '  ' + JSON.stringify(extra))); };
	const problems = [];
	const watch = (pg, logs, tag) => {
		pg.on('console', (m) => {
			const t = m.text().replace(/^\[wgz\] /, '');
			logs.push(t);
			if (m.type() === 'error') problems.push(`${tag} console error: ${t}`);
			if (/^acid .*FAILED/.test(t)) problems.push(`${tag} ${t}`);
		});
		pg.on('pageerror', (e) => { logs.push('PAGEERROR ' + e.message); problems.push(`${tag} pageerror: ${e.message}`); });
	};
	const reported = (logs) => { const t = acidTiles(logs); return t.length > 0 && t.every((n) => acidOk(logs, n)); };

	const page = await browser.newPage({ viewport: { width: 800, height: 500 } });
	const logs = [];
	watch(page, logs, 'keyboard-on page');
	await page.goto(base + '/');

	// Every announced acid tile must report OK; a FAILED or silent one stops the wait (and fails below).
	for (let i = 0; i < 600 && !reported(logs) && !problems.length; i++) await sleep(100);
	check('acid tile list announced', acidTiles(logs).length > 0, logs.filter((l) => l.startsWith('acid')));
	for (const tile of acidTiles(logs)) check('acid ' + tile + ' reported OK', acidOk(logs, tile), logs.filter((l) => l.startsWith('acid ' + tile)));
	check('no console errors or pageerrors while the demo started', problems.length === 0, problems);
	// The timing check: a compute pass timed with timestampWrites, nonzero and inside its frame (the page asks for timestamp-query).
	const timingLine = () => logs.find((l) => l.startsWith('timing compute:'));
	for (let i = 0; i < 100 && !timingLine(); i++) await sleep(100);
	check('timing compute reported OK', /^timing compute: OK/.test(timingLine() || ''), timingLine());
	// The occlusion check: a draw behind the depth buffer resolves to zero, one in front of it to nonzero.
	const occlusionLine = () => logs.find((l) => l.startsWith('occlusion:'));
	for (let i = 0; i < 100 && !occlusionLine(); i++) await sleep(100);
	check('occlusion reported OK', /^occlusion: OK/.test(occlusionLine() || ''), occlusionLine());

	const mark = () => logs.length;
	const waitLog = async (m, re) => { for (let i = 0; i < 100; i++) { if (logs.slice(m).some((l) => re.test(l))) return; await sleep(100); } };
	const since = (i) => logs.slice(i).filter((l) => /^(key|char|text|focus)/.test(l));

	// Record whether keydown was cancelled (final state seen at document level).
	await page.evaluate(() => { window.__prevented = []; document.addEventListener('keydown', (e) => window.__prevented.push([e.code, e.defaultPrevented, e.target.tagName, e.isComposing, e.keyCode])); });

		let m = mark();
		await page.mouse.click(400, 250);
		await sleep(100);
		let ev = since(m);
		check('click focuses canvas: one focus gained', ev.filter((l) => l === 'focus gained').length === 1, ev);

		m = mark();
		await page.keyboard.press('KeyA');
		await page.keyboard.type('bc');
		await sleep(100);
		ev = since(m);
		check('text off: key events, no text', ev.some((l) => l.startsWith('key a down')) && ev.some((l) => l.startsWith('key a up')) && !ev.some((l) => l.startsWith('text')), ev);

		m = mark();
		await page.keyboard.press('KeyA');
		await page.keyboard.down('Shift'); await page.keyboard.press('KeyA'); await page.keyboard.press('Digit1'); await page.keyboard.up('Shift');
		await page.keyboard.down('Control'); await page.keyboard.press('KeyC'); await page.keyboard.up('Control');
		await page.keyboard.press('Space'); await page.keyboard.press('Backspace'); await page.keyboard.press('Tab'); await page.keyboard.press('ArrowLeft');
		await sleep(100);
		ev = since(m);
		check('KeyEvent.char is the DOM key: a, A, !, c under Ctrl, space; none for Backspace, Tab, arrows, modifiers',
			ev.includes('char a down U+0061') && ev.includes('char a down U+0041') && ev.includes('char digit1 down U+0021') && ev.includes('char c down U+0063') && ev.includes('char space down U+0020') && ev.includes('char a up U+0061')
			&& !ev.some((l) => /^char (backspace|tab|arrow_left|shift_left|control_left) /.test(l)), ev);

		m = mark();
		await page.keyboard.down('Shift'); await page.keyboard.press('ArrowLeft'); await page.keyboard.up('Shift');
		await page.keyboard.press('Numpad5');
		await page.keyboard.press('NumpadEnter');
		await sleep(100);
		ev = since(m);
		check('mods and numpad keys', ev.includes('key shift_left down mods=1') && ev.includes('key arrow_left down mods=1') && ev.includes('key numpad5 down mods=0') && ev.includes('key numpad_enter down mods=0') && ev.includes('key shift_left up mods=0'), ev);

		m = mark();
		await page.keyboard.press('Enter');
		await waitLog(m, /^toggle: text input on/);
		await sleep(100);
		ev = since(m);
		check('Enter toggles text input on (no text for Enter itself)', logs.slice(m).some((l) => l.startsWith('toggle: text input on')) && !ev.some((l) => l.startsWith('text')), logs.slice(m));
		check('toggling did not report a spurious focus change', !ev.some((l) => l.startsWith('focus')), ev);
		const active = await page.evaluate(() => document.activeElement && document.activeElement.tagName);
		check('textarea has focus while on', active === 'TEXTAREA', active);

		m = mark();
		await page.keyboard.type('Hi, wgz');
		await sleep(150);
		let texts = since(m).filter((l) => l.startsWith('text'));
		const want = [...'Hi, wgz'].map((c) => 'text U+' + c.codePointAt(0).toString(16).toUpperCase().padStart(4, '0'));
		check('typing with text on: one text event per char', JSON.stringify(texts) === JSON.stringify(want), texts);
		check('keys still flow with textarea focused', since(m).some((l) => l.startsWith('key h down')) || since(m).some((l) => l.startsWith('key shift_left down')), since(m).slice(0, 4));

		m = mark();
		await page.keyboard.insertText('é中😀');
		await sleep(150);
		texts = since(m).filter((l) => l.startsWith('text'));
		check('insertText: astral char is one codepoint', JSON.stringify(texts) === JSON.stringify(['text U+00E9', 'text U+4E2D', 'text U+1F600']), texts);

		m = mark();
		await page.keyboard.press('Space');
		await page.keyboard.press('Backspace');
		await page.keyboard.press('Tab');
		await sleep(100);
		ev = since(m);
		check('Space types a space; Backspace/Tab give keys but no text', ev.filter((l) => l.startsWith('text')).join() === 'text U+0020' && ev.some((l) => l.startsWith('key backspace down')) && ev.some((l) => l.startsWith('key tab down')), ev);

		m = mark();
		await page.keyboard.press('Enter');
		await waitLog(m, /^toggle: text input off/);
		await sleep(100);
		check('Enter toggles text input off', logs.slice(m).some((l) => l.startsWith('toggle: text input off')), logs.slice(m));
		const active2 = await page.evaluate(() => document.activeElement && document.activeElement.tagName);
		check('focus returns to canvas', active2 === 'CANVAS', active2);
		// defaultPrevented per key (document-level view after the shim's handler).
		await page.evaluate(() => { window.__prevented.length = 0; });
		await page.keyboard.press('Space'); await page.keyboard.press('ArrowDown'); await page.keyboard.press('F1'); await page.keyboard.press('KeyA');
		await page.keyboard.down('Control'); await page.keyboard.press('ArrowLeft'); await page.keyboard.up('Control');
		const arr = await page.evaluate(() => window.__prevented);
		const get = (code, nth = 0) => arr.filter(([c]) => c === code)[nth][1];
		check('preventDefault: Space/ArrowDown/F1 yes, KeyA no', get('Space') && get('ArrowDown') && get('F1') && !get('KeyA'), arr);
		check('Ctrl+ArrowLeft not cancelled', arr.filter(([c]) => c === 'ArrowLeft').every(([, p]) => !p), arr);
		check('page did not scroll', (await page.evaluate(() => window.scrollY)) === 0);

		m = mark();
		await page.keyboard.type('xyz');
		await page.keyboard.insertText('q');
		await sleep(150);
		ev = since(m);
		check('text off again: keys only', ev.some((l) => l.startsWith('key x down')) && !ev.some((l) => l.startsWith('text')), ev);

		m = mark();
		await page.evaluate(() => document.activeElement.blur());
		await sleep(100);
		ev = since(m);
		check('blur reports focus lost', ev.includes('focus lost'), ev);

		m = mark();
		await page.mouse.click(300, 200);
		await sleep(100);
		check('click again: focus gained', since(m).includes('focus gained'), since(m));

		// IME composition through CDP (last: the emulated IME keeps pointing at the textarea afterwards).
		m = mark();
		await page.keyboard.press('Enter');
		await waitLog(m, /^toggle: text input on/);
		await sleep(100);
		const cdp = await page.context().newCDPSession(page);
		m = mark();
		await cdp.send('Input.imeSetComposition', { text: 'に', selectionStart: 1, selectionEnd: 1 });
		await cdp.send('Input.imeSetComposition', { text: 'にほ', selectionStart: 2, selectionEnd: 2 });
		await sleep(100);
		check('composition in progress delivers no text', !since(m).some((l) => l.startsWith('text')), since(m));
		let pre = logs.slice(m).filter((l) => l.startsWith('preedit'));
		check('preedit opt-in: each composition update arrives whole, with a cursor', pre.length >= 2 && pre[pre.length - 1].startsWith('preedit "にほ" ') && /^preedit "に" \d+-\d+$/.test(pre[0]), pre);
		const mc = mark();
		await cdp.send('Input.insertText', { text: '日本' });
		await sleep(150);
		texts = since(m).filter((l) => l.startsWith('text'));
		check('IME commit: each codepoint once', JSON.stringify(texts) === JSON.stringify(['text U+65E5', 'text U+672C']), texts);
		const afterCommit = logs.slice(mc).filter((l) => /^(preedit|text)/.test(l));
		const firstText = afterCommit.findIndex((l) => l.startsWith('text'));
		check('preedit is cleared (empty) before the commit text', firstText > 0 && afterCommit[firstText - 1] === 'preedit ""', afterCommit);

		// A cancelled composition ends with an empty preedit and no text.
		m = mark();
		await cdp.send('Input.imeSetComposition', { text: 'ね', selectionStart: 1, selectionEnd: 1 });
		await sleep(100);
		await cdp.send('Input.imeSetComposition', { text: '', selectionStart: 0, selectionEnd: 0 });
		await sleep(150);
		pre = logs.slice(m).filter((l) => /^(preedit|text)/.test(l));
		check('cancelled composition: preedit then an empty preedit, no text', pre.length >= 2 && pre[0].startsWith('preedit "ね"') && pre[pre.length - 1] === 'preedit ""' && !pre.some((l) => l.startsWith('text')), pre);

		// web.cancelComposition() (F2 in the demo) mid-composition: one empty preedit and no text, and typing goes on.
		m = mark();
		await cdp.send('Input.imeSetComposition', { text: 'ぬ', selectionStart: 1, selectionEnd: 1 });
		await sleep(100);
		await page.keyboard.press('F2');
		await waitLog(m, /^cancel composition/);
		await sleep(150);
		pre = logs.slice(m).filter((l) => /^(preedit|text)/.test(l));
		check('cancelComposition: the preedit, then one empty preedit, no text', pre.length === 2 && pre[0].startsWith('preedit "ぬ"') && pre[1] === 'preedit ""', pre);
		m = mark();
		await cdp.send('Input.insertText', { text: 'x' });
		await cdp.send('Input.imeSetComposition', { text: 'ぬ', selectionStart: 1, selectionEnd: 1 });
		await cdp.send('Input.insertText', { text: 'ぬ' });
		await sleep(150);
		texts = since(m).filter((l) => l.startsWith('text'));
		check('after cancelComposition typing and composing go on', JSON.stringify(texts) === JSON.stringify(['text U+0078', 'text U+306C']), logs.slice(m));

		// Held key released on focus loss, before the focus event; stop() restores tabindex/outline.
		await page.evaluate(() => document.activeElement.blur());
		await page.mouse.click(300, 200);
		await sleep(200);
		m = mark();
		await page.keyboard.down('ShiftLeft');
		await sleep(200);
		await page.evaluate(() => document.activeElement.blur());
		await sleep(300);
		ev = since(m);
		const iu = ev.findIndex((l) => l.startsWith('key shift_left up')), il = ev.indexOf('focus lost');
		check('held Shift released before focus lost', iu >= 0 && il > iu, ev);
		await page.keyboard.up('ShiftLeft');
		const before = await page.evaluate(() => { const c = document.getElementById('c'); return [c.getAttribute('tabindex'), c.style.outline]; });
		await page.evaluate(() => window.wgz.stop());
		const after = await page.evaluate(() => { const c = document.getElementById('c'); return [c.getAttribute('tabindex'), c.style.outline, document.querySelectorAll('textarea').length]; });
		check('stop() restores tabindex/outline and removes the textarea', before[0] === '0' && after[0] === null && after[1] === '' && after[2] === 0, { before, after });

	// Pointer enter/leave. The canvas is narrowed so there is page outside it. A hover crossing the edge yields enter then leave;
	// a press-drag-out-release keeps the pointer captured, so the DOM delays pointerleave until the release (down, moves, up, leave).
	{
		const p5 = await browser.newPage({ viewport: { width: 800, height: 500 } });
		const logs5 = [];
		watch(p5, logs5, 'enter/leave page');
		await p5.goto(base + '/');
		for (let i = 0; i < 600 && !reported(logs5) && !problems.length; i++) await sleep(100);
		await p5.evaluate(() => { document.getElementById('wrap').style.right = '400px'; });
		await sleep(300);
		await p5.mouse.move(600, 250);
		await sleep(200);
		const ph = (m) => logs5.slice(m).filter((l) => /^pointer (enter|leave|down|up|cancel) /.test(l)).map((l) => l.split(' ')[1]);
		let m5 = logs5.length;
		await p5.mouse.move(100, 100);
		await p5.mouse.move(120, 110);
		await sleep(200);
		check('mouse onto the canvas: pointer enter, then moves', ph(m5).join() === 'enter' && logs5.slice(m5).some((l) => /^pointer enter .* mouse \(100\.0, 100\.0\)/.test(l)) && logs5.slice(m5).some((l) => l.startsWith('pointer move ')), logs5.slice(m5));
		m5 = logs5.length;
		await p5.mouse.move(600, 250);
		await sleep(200);
		check('mouse off the canvas: pointer leave', ph(m5).join() === 'leave', logs5.slice(m5));
		m5 = logs5.length;
		await p5.mouse.move(100, 100);
		await p5.mouse.down();
		await p5.mouse.move(600, 250, { steps: 4 });
		await sleep(100);
		check('drag out while pressed: no leave yet (captured)', ph(m5).join() === 'enter,down', logs5.slice(m5));
		await p5.mouse.up();
		await sleep(200);
		check('release outside: up, then leave', ph(m5).join() === 'enter,down,up,leave', logs5.slice(m5));
		check('enter/leave: nothing dropped', !logs5.some((l) => l.startsWith('events dropped=')), logs5.filter((l) => l.startsWith('events dropped=')));
		await p5.close();
	}

	// Multi-touch. Chromium's CDP caps Input.dispatchTouchEvent at 16 touch points ("Exceeded maximum touch points limit of 16"),
	// so real browser touches are checked at 16 and 80 contacts are dispatched as synthetic pointer events (each its own pointerId).
	// Both must deliver every down and up, with distinct ids and nothing dropped by the event queue.
	{
		const p4 = await browser.newPage({ viewport: { width: 800, height: 500 }, hasTouch: true });
		const logs4 = [];
		watch(p4, logs4, 'touch page');
		await p4.goto(base + '/');
		for (let i = 0; i < 600 && !reported(logs4) && !problems.length; i++) await sleep(100);
		const ptr = (ph) => logs4.filter((l) => l.startsWith('pointer ' + ph + ' ') && / touch /.test(l)).map((l) => +/id=(\d+)/.exec(l)[1]);
		const sorted = (a) => a.slice().sort((x, y) => x - y).join();
		const dropped = () => logs4.filter((l) => l.startsWith('events dropped='));
		const cdp4 = await p4.context().newCDPSession(p4);
		const grid = (n, dx) => Array.from({ length: n }, (_, i) => ({ x: 20 + (i % 10) * 70 + dx, y: 20 + Math.floor(i / 10) * 55, id: i + 1 }));
		const touch = (type, touchPoints) => cdp4.send('Input.dispatchTouchEvent', { type, touchPoints });
		await touch('touchStart', grid(16, 0));
		for (let k = 1; k <= 5; k++) await touch('touchMove', grid(16, k));
		await touch('touchEnd', []);
		for (let i = 0; i < 50 && ptr('up').length < 16; i++) await sleep(100);
		check('16 CDP touches: 16 distinct ids down, the same 16 up', ptr('down').length === 16 && new Set(ptr('down')).size === 16 && sorted(ptr('down')) === sorted(ptr('up')), [ptr('down'), ptr('up')]);

		// 80 contacts in one synchronous burst (no frame drains in between): 80 downs + 12 rounds of 80 moves + 80 ups is far
		// more than the 1024-event queue, so this also exercises move coalescing; the last position of every contact must survive.
		const m = logs4.length;
		await p4.evaluate(() => {
			const c = document.getElementById('c');
			const fire = (type, id, x, y) => c.dispatchEvent(new PointerEvent(type, { pointerId: 100 + id, pointerType: 'touch', isPrimary: id === 0, clientX: x, clientY: y, button: type === 'pointermove' ? -1 : 0, buttons: type === 'pointerup' ? 0 : 1, pressure: type === 'pointerup' ? 0 : 0.5, bubbles: true }));
			for (let i = 0; i < 80; i++) fire('pointerdown', i, 10 + i, 20);
			for (let k = 1; k <= 12; k++) for (let i = 0; i < 80; i++) fire('pointermove', i, 10 + i, 20 + k);
			for (let i = 0; i < 80; i++) fire('pointerup', i, 10 + i, 33);
		});
		for (let i = 0; i < 100 && logs4.slice(m).filter((l) => l.startsWith('pointer up ')).length < 80; i++) await sleep(100);
		const got = logs4.slice(m).filter((l) => l.startsWith('pointer '));
		const of = (ph) => got.filter((l) => l.startsWith('pointer ' + ph + ' ')).map((l) => +/id=(\d+)/.exec(l)[1]);
		check('80 touches: 80 distinct ids went down', of('down').length === 80 && new Set(of('down')).size === 80, [of('down').length, new Set(of('down')).size]);
		check('80 touches: the same 80 ids came up, none cancelled', sorted(of('down')) === sorted(of('up')) && of('up').length === 80 && of('cancel').length === 0, [of('up').length, of('cancel').length]);
		const lastMove = new Map();
		for (const l of got) { const r = /^pointer move id=(\d+) touch \(([\d.]+), ([\d.]+)\)/.exec(l); if (r) lastMove.set(+r[1], +r[3]); }
		check('80 touches: every contact\'s last move (the 12th round) survived coalescing', lastMove.size === 80 && [...lastMove.values()].every((y) => Math.abs(y - 32) < 1), [lastMove.size, [...lastMove.values()].slice(0, 5)]);
		const orderOk = of('down').every((id) => { const at = (ph) => got.findIndex((l) => l.startsWith(`pointer ${ph} id=${id} `)); return at('down') < at('up') && got.every((l, i) => !l.startsWith(`pointer move id=${id} `) || (i > at('down') && i < at('up'))); });
		check('80 touches: each contact\'s moves stay between its down and its up', orderOk);
		check('80 touches: nothing dropped by the event queue', dropped().length === 0, dropped());
		await p4.close();
	}
	// Keyboard off: the same page with ?keyboard=0.
	{
		const p2 = await browser.newPage({ viewport: { width: 800, height: 500 } });
		const logs2 = [];
		watch(p2, logs2, 'keyboard-off page');
		await p2.goto(base + '/?keyboard=0');
		for (let i = 0; i < 600 && !reported(logs2) && !problems.length; i++) await sleep(100);
		await p2.mouse.click(400, 250);
		await p2.keyboard.press('KeyA'); await p2.keyboard.press('Enter'); await p2.keyboard.type('hi');
		await sleep(400);
		const st = await p2.evaluate(() => { const c = document.getElementById('c'); return { active: document.activeElement.tagName, tabindex: c.getAttribute('tabindex'), textareas: document.querySelectorAll('textarea').length }; });
		check('keyboard off: click does not focus the canvas, no tabindex, no textarea', st.active === 'BODY' && st.tabindex === null && st.textareas === 0, st);
		check('keyboard off: no key/text/focus events', !logs2.some((l) => /^(key|text|focus) /.test(l)), logs2.filter((l) => /key|focus/.test(l)));
	}
	// Preedit off: ?preedit=0 is the keyboard-on page without the opt-in. Composition produces no preedit, the commit still arrives.
	{
		const p6 = await browser.newPage({ viewport: { width: 800, height: 500 } });
		const logs6 = [];
		watch(p6, logs6, 'preedit-off page');
		await p6.goto(base + '/?preedit=0');
		for (let i = 0; i < 600 && !reported(logs6) && !problems.length; i++) await sleep(100);
		await p6.mouse.click(400, 250);
		await p6.keyboard.press('Enter');
		for (let i = 0; i < 50 && !logs6.some((l) => l.startsWith('toggle: text input on')); i++) await sleep(100);
		const cdp6 = await p6.context().newCDPSession(p6);
		await cdp6.send('Input.imeSetComposition', { text: 'に', selectionStart: 1, selectionEnd: 1 });
		await cdp6.send('Input.imeSetComposition', { text: 'にほ', selectionStart: 2, selectionEnd: 2 });
		await sleep(100);
		await cdp6.send('Input.insertText', { text: '日本' });
		await sleep(200);
		check('preedit off: no preedit event, the commit still arrives', !logs6.some((l) => l.startsWith('preedit')) && logs6.filter((l) => l.startsWith('text U+')).join() === 'text U+65E5,text U+672C', logs6.filter((l) => /^(preedit|text)/.test(l)));
		await p6.close();
	}
	// Idle gating: ?idle=1 makes the demo answer .idle once settled; frames then run only after a wake.
	{
		const p3 = await browser.newPage({ viewport: { width: 800, height: 500 } });
		const logs3 = [];
		watch(p3, logs3, 'idle page');
		await p3.goto(base + '/?idle=1');
		for (let i = 0; i < 600 && !reported(logs3) && !problems.length; i++) await sleep(100);
		const frames = () => p3.evaluate(() => window.__frames);
		// Stopped once two reads 300 ms apart agree.
		const settle = async () => { let a = await frames(); for (let i = 0; i < 40; i++) { await sleep(300); const b = await frames(); if (b === a) return b; a = b; } return -1; };
		const idleAt = await settle();
		check('idle page: acid tiles reported OK', reported(logs3), logs3.filter((l) => l.startsWith('acid')));
		check('idle page: frame calls stop after the demo answers idle', idleAt >= 30, idleAt);
		await sleep(600);
		check('idle page: still no frames 600 ms later', (await frames()) === idleAt, [idleAt, await frames()]);

		await p3.mouse.move(300, 200);
		await sleep(300);
		const afterMove = await frames();
		check('idle page: pointer input wakes a frame, then it idles again', afterMove > idleAt && (await settle()) === (await frames()), [idleAt, afterMove]);

		let base3 = await settle();
		await p3.mouse.click(400, 250);
		await sleep(300);
		check('idle page: a click resumes frame calls', (await frames()) > base3, [base3, await frames()]);
		check('idle page: the click reached the app', logs3.some((l) => l.startsWith('pointer down')), logs3.filter((l) => l.startsWith('pointer')));

		base3 = await settle();
		await p3.keyboard.press('KeyA');
		await sleep(300);
		check('idle page: a key wakes a frame', (await frames()) > base3, [base3, await frames()]);

		base3 = await settle();
		await p3.setViewportSize({ width: 640, height: 400 });
		await sleep(400);
		check('idle page: a canvas resize wakes a frame', (await frames()) > base3 && logs3.some((l) => /^resize 640x400/.test(l)), [base3, await frames(), logs3.filter((l) => l.startsWith('resize'))]);

		base3 = await settle();
		await p3.evaluate(() => { window.wgz.wake(); window.wgz.wake(); window.wgz.wake(); });
		await sleep(300);
		const woken = (await frames()) - base3;
		check('idle page: JS wake() runs exactly one frame for three wakes', woken === 1, woken);
		await p3.close();
	}
	check('no console errors, pageerrors or FAILED acid tiles in the whole run', problems.length === 0, problems);
	const bad = results.filter((r) => !r).length;
	console.log(`${results.length - bad}/${results.length} checks passed`);
	return bad === 0;
}

(async () => {
	if (!fs.existsSync(path.join(ROOT, 'index.html'))) throw new Error(`${ROOT} missing (zig build web-demo)`);
	const chromium = loadChromium();
	let exe;
	try { exe = process.env.WGZ_CHROMIUM || chromium.executablePath(); } catch (e) { skip('no Chromium path from Playwright: ' + e.message); }
	if (!exe || !fs.existsSync(exe)) skip(`Chromium not found at ${exe} (set WGZ_CHROMIUM or install the revision playwright-core pins)`);
	let server, browser, ok = false;
	try {
		server = await serve();
		browser = await chromium.launch({
			executablePath: exe,
			args: ['--enable-unsafe-webgpu', '--use-angle=swiftshader', '--enable-features=Vulkan', '--ignore-gpu-blocklist', '--no-sandbox'],
		});
		ok = await run(browser, `http://127.0.0.1:${server.address().port}`);
	} finally {
		if (browser) await browser.close().catch(() => {});
		if (server) { server.closeAllConnections(); await new Promise((r) => server.close(r)); }
	}
	process.exit(ok ? 0 : 1);
})().catch((e) => { console.error(e); process.exit(2); });
