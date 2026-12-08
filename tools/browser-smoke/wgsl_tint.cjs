// Tint's verdict on WGSL files, from headless Chromium (`zig build wgsl-tint -- file.wgsl...`; `wgsl-oracle` runs it too).
// One JSON object per line on stdout: {"file", "accept": true}, or {"file", "accept": false, "line", "col", "message"}, with the
// first error's 1-based line, byte column and first message line (parsed from the validation scope's text, whose columns are
// bytes; getCompilationInfo's are UTF-16 units), and "text", the scope's whole text.
// A page on 127.0.0.1 is a secure context (navigator.gpu needs one). Per file: pushErrorScope('validation'),
// createShaderModule, getCompilationInfo, popErrorScope. The verdict is "an error message is present".
// Launch flags are smoke.cjs's. Exit 0 on success or skip (no Playwright or Chromium: a message on stderr, nothing on stdout),
// 2 on an exception.
// WGZ_PLAYWRIGHT: path of a playwright package (default: playwright-core from tools/browser-smoke/node_modules, `npm ci` there);
// WGZ_CHROMIUM: Chromium executable (default: the one playwright-core's pinned revision installs under ~/.cache/ms-playwright).
const fs = require('node:fs');
const http = require('node:http');

// The features of the WGSL extensions, which the device asks for where the adapter has them so that Tint judges `enable`.
const extensionFeatures = ['shader-f16', 'clip-distances', 'dual-source-blending', 'subgroups'];

const skip = (why) => { console.error('wgsl-tint: SKIPPED, ' + why); process.exit(0); };

function loadChromium() {
	const spec = process.env.WGZ_PLAYWRIGHT || 'playwright-core';
	try { return require(spec).chromium; } catch (e) {
		if (e.code === 'MODULE_NOT_FOUND') skip(`${spec} not found (run \`npm ci\` in tools/browser-smoke or set WGZ_PLAYWRIGHT)`);
		throw e;
	}
}

// `Error while parsing WGSL: :L:C error: first line` from a scope error's text; null if it has another shape.
function parseScope(text) {
	const m = /:(\d+):(\d+) error: ([^\n]*)/.exec(text || '');
	return m ? { line: Number(m[1]), col: Number(m[2]), message: m[3] } : null;
}

async function main() {
	const files = process.argv.slice(2);
	const chromium = loadChromium();
	let exe;
	try { exe = process.env.WGZ_CHROMIUM || chromium.executablePath(); } catch (e) { skip('no Chromium path from Playwright: ' + e.message); }
	if (!fs.existsSync(exe)) skip('Chromium not installed at ' + exe);
	const server = http.createServer((req, res) => res.writeHead(200, { 'content-type': 'text/html' }).end('<!doctype html><title>wgsl-tint</title>'));
	await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
	const browser = await chromium.launch({
		executablePath: exe,
		args: ['--enable-unsafe-webgpu', '--use-angle=swiftshader', '--enable-features=Vulkan', '--ignore-gpu-blocklist', '--no-sandbox'],
	});
	try {
		const page = await browser.newPage();
		await page.goto('http://127.0.0.1:' + server.address().port + '/');
		console.error('wgsl-tint: ' + await page.evaluate(() => navigator.userAgent));
		for (const file of files) {
			const code = fs.readFileSync(file, 'utf8');
			const r = await page.evaluate(async ({ code, extensions }) => {
				const adapter = await navigator.gpu.requestAdapter();
				if (!adapter) return { failed: 'no WebGPU adapter' };
				const device = await adapter.requestDevice({ requiredFeatures: [...adapter.features].filter((f) => extensions.includes(f)) });
				device.pushErrorScope('validation');
				const module = device.createShaderModule({ code });
				const info = await module.getCompilationInfo();
				const err = await device.popErrorScope();
				device.destroy();
				return { errors: info.messages.filter((m) => m.type === 'error').map((m) => m.message), scope: err ? err.message : null };
			}, { code, extensions: extensionFeatures });
			if (r.failed) throw new Error(r.failed);
			if (!r.errors.length && r.scope === null) { console.log(JSON.stringify({ file, accept: true })); continue; }
			const at = parseScope(r.scope) || { line: 0, col: 0, message: (r.errors[0] || r.scope).split('\n')[0] };
			console.log(JSON.stringify({ file, accept: false, ...at, text: r.scope || r.errors.join('\n') }));
		}
	} finally {
		await browser.close();
		server.close();
	}
}

main().catch((e) => { console.error(e); process.exit(2); });
