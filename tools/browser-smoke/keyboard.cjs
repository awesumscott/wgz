// Manual headless-Chromium smoke of keyboard, text and focus input against the web demo (24 checks; written by the W3
// lane, 2026-10-16). Not wired into the build yet (tracker task). Run:
//   zig build web-demo && cd zig-out/web-demo && sed 's/keyboard: true,\?//' index.html > index_nokb.html
//   python3 -m http.server 8731 &   then   node ../../tools/browser-smoke/keyboard.cjs 8731
// WGZ_PLAYWRIGHT: path of a `playwright` package (default: A2's tests/web copy); WGZ_CHROMIUM: Chromium executable.
const { chromium } = require(process.env.WGZ_PLAYWRIGHT || '/mnt/c/dev/csharp/sketches/DITest/tests/web/node_modules/playwright');
const port = process.argv[2];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
(async () => {
	const browser = await chromium.launch({
		executablePath: process.env.WGZ_CHROMIUM || process.env.HOME + '/.cache/ms-playwright/chromium-1243/chrome-linux64/chrome',
		args: ['--enable-unsafe-webgpu', '--use-angle=swiftshader', '--enable-features=Vulkan', '--ignore-gpu-blocklist', '--no-sandbox'],
	});
	const page = await browser.newPage({ viewport: { width: 800, height: 500 } });
	const logs = [];
	page.on('console', (m) => logs.push(m.text().replace(/^\[wgz\] /, '')));
	page.on('pageerror', (e) => logs.push('PAGEERROR ' + e.message));
	await page.goto(`http://localhost:${port}/`);
	await page.waitForFunction(() => document.getElementById('log').textContent.includes('selftest writeTexture'), null, { timeout: 30000 });
	const mark = () => logs.length;
	const waitLog = async (m, re) => { for (let i = 0; i < 100; i++) { if (logs.slice(m).some((l) => re.test(l))) return; await sleep(100); } };
	const since = (i) => logs.slice(i).filter((l) => /^(key|text|focus)/.test(l));
	const results = [];
	const check = (name, ok, extra) => { results.push(ok); console.log((ok ? 'PASS ' : 'FAIL ') + name + (ok ? '' : '  ' + JSON.stringify(extra))); };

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
	const prev = Object.fromEntries((await page.evaluate(() => window.__prevented)).map(([c, p]) => [c + (p ? '' : ''), p]).reverse());
	const arr = await page.evaluate(() => window.__prevented);
	const get = (code, nth = 0) => arr.filter(([c]) => c === code)[nth][1];
	check('preventDefault: Space/ArrowDown/F1 yes, KeyA no, Ctrl+ArrowLeft no', get('Space') && get('ArrowDown') && get('F1') && !get('KeyA') && !get('ArrowLeft', 0) === false ? false : (get('Space') && get('ArrowDown') && get('F1') && !get('KeyA')), arr);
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
	await cdp.send('Input.insertText', { text: '日本' });
	await sleep(150);
	texts = since(m).filter((l) => l.startsWith('text'));
	check('IME commit: each codepoint once', JSON.stringify(texts) === JSON.stringify(['text U+65E5', 'text U+672C']), texts);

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
	// Keyboard off (default): a copy of the demo page without the option.
	{
		const p2 = await browser.newPage({ viewport: { width: 800, height: 500 } });
		const logs2 = [];
		p2.on('console', (mm) => logs2.push(mm.text()));
		await p2.goto(`http://localhost:${port}/index_nokb.html`);
		await p2.waitForFunction(() => document.getElementById('log').textContent.includes('selftest writeTexture'), null, { timeout: 30000 });
		await p2.mouse.click(400, 250);
		await p2.keyboard.press('KeyA'); await p2.keyboard.press('Enter'); await p2.keyboard.type('hi');
		await sleep(400);
		const st = await p2.evaluate(() => { const c = document.getElementById('c'); return { active: document.activeElement.tagName, tabindex: c.getAttribute('tabindex'), textareas: document.querySelectorAll('textarea').length }; });
		check('keyboard off: click does not focus the canvas, no tabindex, no textarea', st.active === 'BODY' && st.tabindex === null && st.textareas === 0, st);
		check('keyboard off: no key/text/focus events', !logs2.some((l) => /^\[wgz\] (key|text|focus)/.test(l)) && !logs2.some((l) => /(^| )(key|text|focus) /.test(l.replace('[wgz] ', ''))), logs2.filter((l) => /key|focus/.test(l)));
		const pk = await p2.evaluate(() => 1);
	}
	console.log('errors:', logs.filter((l) => /^(ERROR|PAGEERROR)/.test(l)));
	await browser.close();
	const bad = results.filter((r) => !r).length;
	console.log(`${results.length - bad}/${results.length} checks passed`);
	process.exit(bad ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
