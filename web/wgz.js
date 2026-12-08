// wgz web host: instantiates a wgz wasm module and implements, on top of the browser's WebGPU,
// exactly the `wgpu*` functions of webgpu.h that wgz calls (the wasm imports them from "env").
// Hand written, no bundler, no dependencies. Follows the webgpu.h revision pinned by wgz
// (see wgz_enums.js, generated from that header).
//
// Design
//  - Handles: every JS object handed to wasm lives in a handle table (index = the wasm-side
//    pointer value; 0 is null) with a reference count. wgpuXRelease drops one reference and frees
//    the slot at zero. Objects themselves are garbage collected by the browser.
//  - Structs: the wasm32 C layout of every struct the shim reads is emitted by the wasm itself
//    (`wgz_layout_ptr/len`, built at comptime from the translated header) and parsed at startup,
//    so no offsets are hard-coded here. By-value struct parameters (callback infos, adapter info,
//    surface capabilities) arrive as pointers to a caller copy, as the wasm C ABI dictates, and
//    `uint64_t`/`WGPUFuture` values arrive and return as BigInt.
//  - Strings: WGPUStringView {data, length}; data == 0 is "absent", length == 0xFFFFFFFF
//    (WGPU_STRLEN) means NUL-terminated. Strings going the other way are copied into wasm memory
//    through the exported `wgz_alloc` / `wgz_free`.
//  - Async: callbacks (map, request adapter/device, uncaptured error) are indirect-function-table
//    entries called from a later task, never re-entrantly. Adapter and device acquisition happens
//    in JS *before* wasm code runs (`start`), so apps get a ready device; the callback-style
//    wgpuInstanceRequestAdapter / wgpuAdapterRequestDevice are implemented too for code that
//    wants to do it from wasm.
//  - Canvas: a `Surface` handle wraps the canvas's "webgpu" context. Presentation is implicit.
//  - Frames/input: JS owns requestAnimationFrame and calls the exported `wgz_web_frame(ms)`, which returns a TickResult word
//    (0 render, 1 idle, 2 poll; a void app frame returns 0). After an idle answer rAF is not re-armed until input, a resize or
//    `wgz_web_wake()` (the import behind `web.wake()`) restarts it, see `createFrameScheduler`;
//    pointer events, wheel and canvas resizes go to `wgz_web_pointer` / `wgz_web_wheel` / `wgz_web_resize` (a wasm queue).
//  - Keyboard: the canvas gets a tabindex and keydown/keyup become `wgz_web_key(ordinal, down, repeat, mods, ms, char)` (physical
//    `e.code` through KEY_CODES; `char` is `keyChar(e.key)`, the codepoint `e.key` types, 0 for a name like Enter or Dead). Committed text comes from a hidden <textarea> next to the canvas, focused only while the
//    wasm has text input on (`wgz_web_set_text_input` import) and delivered as `wgz_web_text(codepoint)`; focus entering or
//    leaving the canvas+textarea pair becomes `wgz_web_focus(0|1)`. With `preedit: true` the composition in progress is also
//    delivered, whole, as `wgz_web_preedit(ptr, len, cursorStart, cursorEnd)` (UTF-8; an empty one clears).

import { names, ids, pointerPhase, wheelUnit } from './wgz_enums.js';

const U32_MAX = 0xffffffff;
const U64_MAX = 0xffffffffffffffffn;
const enc = new TextEncoder();
const dec = new TextDecoder();

/** Reverse lookup tables (WebGPU string -> header value). */
const rev = {};
for (const [k, arr] of Object.entries(names)) {
	rev[k] = new Map();
	arr.forEach((s, i) => { if (s) rev[k].set(s, i); });
}

/** Maps a header enum value to its WebGPU string; Undefined / unknown give undefined. */
const en = (enumName, v) => names[enumName][v] ?? undefined;

/** The first value of wgz's own features (`src/port/shader_abi.zig`), which no WebGPU feature name covers. */
export const WGZ_FEATURE_BASE = 0x7A471000;

/**
 * wgz's own features a browser can have, by value, each with its test of the browser (such as
 * `navigator.gpu.wgslLanguageFeatures.has(…)`). A web-tier one joins when the shim implements its slice; a native-tier one never does.
 * @type {Map<number, () => boolean>}
 */
export const wgzFeatures = new Map();

/** wgz's `immediates` (`var<immediate>`, `setImmediates`): the browser's WGSL language feature `immediate_address_space`. */
export const immediates = WGZ_FEATURE_BASE;

/** Whether the browser has the WGSL language feature `immediate_address_space`, and with it `setImmediates`. */
export function immediatesAvailable() {
	return globalThis.navigator?.gpu?.wgslLanguageFeatures?.has('immediate_address_space') ?? false;
}

wgzFeatures.set(immediates, immediatesAvailable);

/** Whether `target` (a GPUAdapter or GPUDevice) has the feature `f`: a webgpu.h `WGPUFeatureName` or one of wgz's own. */
export function hasFeature(target, f) {
	if (f >= WGZ_FEATURE_BASE) {
		const test = wgzFeatures.get(f);
		return test !== undefined && test();
	}
	const n = en('FeatureName', f);
	return n !== undefined && target.features.has(n);
}

/**
 * The browser's names for the features a device request requires (`values`, webgpu.h or wgz values), and the first one `adapter`
 * lacks as `missing` (null when it has them all). wgz's own features have no browser name: the browser needs no request for them.
 */
export function requiredFeatures(adapter, values) {
	const out = [];
	for (const f of values) {
		if (!hasFeature(adapter, f)) return { names: out, missing: f };
		if (f < WGZ_FEATURE_BASE) out.push(en('FeatureName', f));
	}
	return { names: out, missing: null };
}

class Surface {
	constructor(canvas) {
		this.canvas = canvas;
		this.ctx = canvas.getContext('webgpu');
		if (!this.ctx) throw new Error('canvas.getContext("webgpu") failed');
	}
}

export class Host {
	constructor(log) {
		this.log = log || (() => {});
		this.objs = [null];
		this.rcs = [0];
		this.freeSlots = [];
		this.maps = new WeakMap(); // GPUBuffer -> active mapping state
		this.exports = null;
		this.memory = null;
		this.textInput = null; // the hidden-textarea controller, set by start()
		this.wake = () => {}; // schedules a frame, set by start()
		this.table = null;
		this.L = null;
		this._buf = null;
	}

	// ------------------------------------------------------------ handle table

	add(o) {
		if (o === null || o === undefined) return 0;
		const h = this.freeSlots.pop();
		if (h === undefined) {
			this.objs.push(o);
			this.rcs.push(1);
			return this.objs.length - 1;
		}
		this.objs[h] = o;
		this.rcs[h] = 1;
		return h;
	}
	get(h) { return h === 0 ? undefined : this.objs[h]; }
	release(h) {
		if (h === 0) return;
		if (--this.rcs[h] <= 0) {
			this.objs[h] = null;
			this.freeSlots.push(h);
		}
	}

	// ------------------------------------------------------------ wasm memory

	bind(instance) {
		this.exports = instance.exports;
		this.memory = this.exports.memory;
		this.table = this.exports.__indirect_function_table;
		const text = dec.decode(new Uint8Array(this.memory.buffer, this.exports.wgz_layout_ptr(), this.exports.wgz_layout_len()));
		this.L = {};
		for (const line of text.split('\n')) {
			if (!line) continue;
			const [name, size, fields] = line.split(':');
			const s = { $size: Number(size), $fsz: {} };
			for (const f of fields.split(',')) {
				if (!f) continue;
				const [fname, rest] = f.split('=');
				const [off, sz] = rest.split('/');
				s[fname] = Number(off);
				s.$fsz[fname] = Number(sz);
			}
			this.L[name] = s;
		}
	}
	get dv() {
		const b = this.memory.buffer;
		if (b !== this._buf) {
			this._buf = b;
			this._dv = new DataView(b);
			this._u8 = new Uint8Array(b);
		}
		return this._dv;
	}
	get u8() { this.dv; return this._u8; }

	u32(p) { return this.dv.getUint32(p, true); }
	i32(p) { return this.dv.getInt32(p, true); }
	u16(p) { return this.dv.getUint16(p, true); }
	f32(p) { return this.dv.getFloat32(p, true); }
	f64(p) { return this.dv.getFloat64(p, true); }
	u64(p) { return Number(this.dv.getBigUint64(p, true)); }
	/** A u64 where all-ones (WGPU_WHOLE_SIZE) means "to the end": returns undefined for that. */
	size64(p) {
		const b = this.dv.getBigUint64(p, true);
		return b === U64_MAX ? undefined : Number(b);
	}
	bool(p) { return this.u32(p) !== 0; }
	w32(p, v) { this.dv.setUint32(p, v >>> 0, true); }
	w64(p, v) { this.dv.setBigUint64(p, BigInt(v), true); }

	/** Reads a WGPUStringView at p; undefined when absent. */
	str(p) {
		const L = this.L.StringView;
		const data = this.u32(p + L.data);
		if (data === 0) return undefined;
		let len = this.u32(p + L.length);
		if (len === U32_MAX) {
			len = 0;
			const u8 = this.u8;
			while (u8[data + len] !== 0) len++;
		}
		return dec.decode(new Uint8Array(this.memory.buffer, data, len));
	}
	/** Copies a JS string into wasm memory (free with `free`). Returns [ptr, byteLength]. */
	alloc(s) {
		const bytes = enc.encode(s);
		const ptr = this.exports.wgz_alloc(bytes.length + 1);
		this.u8.set(bytes, ptr);
		this.u8[ptr + bytes.length] = 0;
		return [ptr, bytes.length];
	}
	free(ptr) { if (ptr) this.exports.wgz_free(ptr); }
	/** Writes a StringView {ptr,len} (or the null view for undefined) at p. Returns the data ptr to free later. */
	writeStr(p, s) {
		const L = this.L.StringView;
		if (s === undefined || s === null || s === '') {
			this.w32(p + L.data, 0);
			this.w32(p + L.length, U32_MAX);
			return 0;
		}
		const [ptr, len] = this.alloc(s);
		this.w32(p + L.data, ptr);
		this.w32(p + L.length, len);
		return ptr;
	}

	// ------------------------------------------------------------ callbacks

	/** Reads a *CallbackInfo struct (all share the callback/userdata layout). */
	cbInfo(structName, p) {
		const L = this.L[structName];
		return { fn: this.u32(p + L.callback), ud1: this.u32(p + L.userdata1), ud2: this.u32(p + L.userdata2) };
	}
	/** Calls a wasm callback with (…args, message*, ud1, ud2) style; `msgAt` is the index to insert the message pointer. */
	fire(info, args, message) {
		if (!info.fn) return;
		const [mp] = this.alloc(message || '');
		const sv = this.exports.wgz_alloc(8);
		const L = this.L.StringView;
		this.w32(sv + L.data, message ? mp : 0);
		this.w32(sv + L.length, message ? enc.encode(message).length : U32_MAX);
		try {
			this.table.get(info.fn)(...args, sv, info.ud1, info.ud2);
		} catch (e) {
			this.log(0, `wgz: exception in wasm callback: ${e && e.message || e}`);
			throw e;
		} finally {
			this.free(sv);
			this.free(mp);
		}
	}

	// ------------------------------------------------------------ descriptor readers

	constants(count, ptr) {
		if (!count) return undefined;
		const L = this.L.ConstantEntry;
		const out = {};
		for (let i = 0; i < count; i++) {
			const e = ptr + i * L.$size;
			out[this.str(e + L.key)] = this.f64(e + L.value);
		}
		return out;
	}
	extent(p) {
		const L = this.L.Extent3D;
		return [this.u32(p + L.width), this.u32(p + L.height), this.u32(p + L.depthOrArrayLayers)];
	}
	texelCopyTexture(p) {
		const L = this.L.TexelCopyTextureInfo;
		const O = this.L.Origin3D;
		const o = p + L.origin;
		return {
			texture: this.get(this.u32(p + L.texture)),
			mipLevel: this.u32(p + L.mipLevel),
			origin: [this.u32(o + O.x), this.u32(o + O.y), this.u32(o + O.z)],
			aspect: en('TextureAspect', this.u32(p + L.aspect)),
		};
	}
	texelCopyLayout(p) {
		const L = this.L.TexelCopyBufferLayout;
		const bpr = this.u32(p + L.bytesPerRow);
		const rpi = this.u32(p + L.rowsPerImage);
		return {
			offset: this.u64(p + L.offset),
			bytesPerRow: bpr === U32_MAX ? undefined : bpr,
			rowsPerImage: rpi === U32_MAX ? undefined : rpi,
		};
	}
	texelCopyBuffer(p) {
		const L = this.L.TexelCopyBufferInfo;
		return { buffer: this.get(this.u32(p + L.buffer)), ...this.texelCopyLayout(p + L.layout) };
	}
	/** A pass's `GPUPassTimestampWrites` from a `WGPUPassTimestampWrites` at `p` (0: none, undefined). */
	passTimestampWrites(p) {
		if (!p) return undefined;
		const W = this.L.PassTimestampWrites;
		const b = this.u32(p + W.beginningOfPassWriteIndex), e = this.u32(p + W.endOfPassWriteIndex);
		const tw = { querySet: this.get(this.u32(p + W.querySet)) };
		if (b !== U32_MAX) tw.beginningOfPassWriteIndex = b;
		if (e !== U32_MAX) tw.endOfPassWriteIndex = e;
		return tw;
	}
	blendComponent(p) {
		const L = this.L.BlendComponent;
		return {
			operation: en('BlendOperation', this.u32(p + L.operation)),
			srcFactor: en('BlendFactor', this.u32(p + L.srcFactor)),
			dstFactor: en('BlendFactor', this.u32(p + L.dstFactor)),
		};
	}
	stencilFace(p) {
		const L = this.L.StencilFaceState;
		return {
			compare: en('CompareFunction', this.u32(p + L.compare)),
			failOp: en('StencilOperation', this.u32(p + L.failOp)),
			depthFailOp: en('StencilOperation', this.u32(p + L.depthFailOp)),
			passOp: en('StencilOperation', this.u32(p + L.passOp)),
		};
	}
	optBool(v) { return v === 2 ? undefined : v === 1; }

	stageDesc(p, L) {
		return {
			module: this.get(this.u32(p + L.module)),
			entryPoint: this.str(p + L.entryPoint),
			constants: this.constants(this.u32(p + L.constantCount), this.u32(p + L.constants)),
		};
	}

	// ------------------------------------------------------------ device registration

	/** Hooks error/loss reporting on a device. */
	watchDevice(device, errInfo) {
		const h = { devicePtr: 0 };
		device.addEventListener('uncapturederror', (ev) => {
			const err = ev.error;
			const msg = err && err.message || String(err);
			this.log(0, `WebGPU ${err && err.constructor && err.constructor.name || 'error'}: ${msg}`);
			if (errInfo && errInfo.fn) {
				const E = ids.ErrorType;
				const type = err instanceof GPUValidationError ? E.Validation : err instanceof GPUOutOfMemoryError ? E.OutOfMemory : err instanceof GPUInternalError ? E.Internal : E.Unknown;
				if (!h.devicePtr) h.devicePtr = this.exports.wgz_alloc(4);
				this.w32(h.devicePtr, this.add(device));
				this.fire(errInfo, [h.devicePtr, type], msg);
			}
		});
		// The browser resolves `lost` with reason 'destroyed' only for the app's own device.destroy(): a deliberate shutdown, logged at debug (3) rather than as an error.
		device.lost.then((info) => this.log(info.reason === 'destroyed' ? 3 : 0, `WebGPU device lost (${info.reason}): ${info.message}`));
	}

	async requestAdapter(o) {
		if (!navigator.gpu) throw new Error('WebGPU is required but navigator.gpu is unavailable (needs a secure context such as https or localhost, and a WebGPU-capable browser)');
		return navigator.gpu.requestAdapter(o);
	}
	async requestDevice(adapter, desc) {
		return adapter.requestDevice(desc);
	}
}

/** Builds the wasm import object ("env") over `h`. Method-style entries are what tools/check_imports.zig scans. */
function makeImports(h) {
	const T = (v) => h.get(v);
	const E = ids;
	return {
		// ---------------------------------------------------------- host services
		wgz_web_log(level, ptr, len) {
			const msg = dec.decode(new Uint8Array(h.memory.buffer, ptr, len));
			h.log(level, msg);
		},

		wgz_web_now_ms() { return performance.now(); },

		// `web.wake()`: schedule a frame if none is pending. Bound by `start`.
		wgz_web_wake() { h.wake(); },

		// Turns the hidden textarea on (placed at the caret box, in physical canvas pixels) or off. Set up by `start`.
		wgz_web_set_text_input(enabled, x, y, w, hgt) {
			if (h.textInput) h.textInput.set(!!enabled, { x, y, width: w, height: hgt });
		},

		// `web.cancelComposition()`: ends the textarea's composition without its text. Set up by `start`.
		wgz_web_cancel_composition() {
			if (h.textInput) h.textInput.cancel();
		},

		// ---------------------------------------------------------- instance / adapter / device
		wgpuCreateInstance(desc) { return h.add({ kind: 'instance' }); },
		wgpuInstanceRelease(i) { h.release(i); },
		wgpuInstanceProcessEvents(i) { /* callbacks are delivered by the JS event loop */ },
		wgpuInstanceRequestAdapter(instance, options, info) {
			const L = h.L.RequestAdapterOptions;
			const o = options ? {
				powerPreference: en('PowerPreference', h.u32(options + L.powerPreference)),
				forceFallbackAdapter: h.bool(options + L.forceFallbackAdapter),
			} : {};
			const cb = h.cbInfo('RequestAdapterCallbackInfo', info);
			h.requestAdapter(o).then(
				(a) => h.fire(cb, a ? [E.RequestAdapterStatus.Success, h.add(a)] : [E.RequestAdapterStatus.Unavailable, 0], a ? '' : 'no adapter'),
				(e) => h.fire(cb, [E.RequestAdapterStatus.Error, 0], String(e && e.message || e)));
			return 0n;
		},
		wgpuAdapterRelease(a) { h.release(a); },
		wgpuAdapterHasFeature(a, f) { return hasFeature(T(a), f) ? 1 : 0; },
		wgpuAdapterGetLimits(a, out) { h.writeLimits(T(a).limits, out); return E.Status.Success; },
		wgpuAdapterGetInfo(a, out) {
			const info = T(a).info || {};
			const L = h.L.AdapterInfo;
			h.writeStr(out + L.vendor, info.vendor);
			h.writeStr(out + L.architecture, info.architecture);
			h.writeStr(out + L.device, info.device);
			h.writeStr(out + L.description, info.description);
			h.w32(out + L.backendType, E.BackendType.WebGPU);
			h.w32(out + L.adapterType, E.AdapterType.Unknown);
			h.w32(out + L.vendorID, 0);
			h.w32(out + L.deviceID, 0);
			h.w32(out + L.subgroupMinSize, info.subgroupMinSize || 0);
			h.w32(out + L.subgroupMaxSize, info.subgroupMaxSize || 0);
			return E.Status.Success;
		},
		wgpuAdapterInfoFreeMembers(p) {
			const L = h.L.AdapterInfo;
			const S = h.L.StringView;
			for (const f of ['vendor', 'architecture', 'device', 'description']) h.free(h.u32(p + L[f] + S.data));
		},
		wgpuAdapterRequestDevice(adapter, desc, info) {
			const L = h.L.DeviceDescriptor;
			const o = { label: undefined };
			let errInfo = null;
			let missing = null;
			if (desc) {
				o.label = h.str(desc + L.label);
				const n = h.u32(desc + L.requiredFeatureCount);
				const fp = h.u32(desc + L.requiredFeatures);
				const values = [];
				for (let i = 0; i < n; i++) values.push(h.u32(fp + 4 * i));
				({ names: o.requiredFeatures, missing } = requiredFeatures(T(adapter), values));
				const lim = h.u32(desc + L.requiredLimits);
				if (lim) o.requiredLimits = h.readLimits(lim);
				errInfo = h.cbInfo('UncapturedErrorCallbackInfo', desc + L.uncapturedErrorCallbackInfo);
			}
			const cb = h.cbInfo('RequestDeviceCallbackInfo', info);
			if (missing !== null) {
				h.fire(cb, [E.RequestDeviceStatus.Error, 0], `required feature ${missing} is not supported by this adapter`);
				return 0n;
			}
			h.requestDevice(T(adapter), o).then(
				(d) => { h.watchDevice(d, errInfo); h.fire(cb, [E.RequestDeviceStatus.Success, h.add(d)], ''); },
				(e) => h.fire(cb, [E.RequestDeviceStatus.Error, 0], String(e && e.message || e)));
			return 0n;
		},
		wgpuDeviceRelease(d) { h.release(d); },
		wgpuDeviceHasFeature(d, f) { return hasFeature(T(d), f) ? 1 : 0; },
		wgpuDeviceGetQueue(d) { return h.add(T(d).queue); },

		// ---------------------------------------------------------- device: resource creation
		wgpuDeviceCreateBuffer(dev, p) {
			const L = h.L.BufferDescriptor;
			const buf = T(dev).createBuffer({
				label: h.str(p + L.label),
				size: h.u64(p + L.size),
				usage: h.u64(p + L.usage) & 0x3ff,
				mappedAtCreation: h.bool(p + L.mappedAtCreation),
			});
			if (h.bool(p + L.mappedAtCreation)) h.maps.set(buf, { mode: 2, offset: 0, size: buf.size, ranges: [] });
			return h.add(buf);
		},
		wgpuDeviceCreateQuerySet(dev, p) {
			const L = h.L.QuerySetDescriptor;
			return h.add(T(dev).createQuerySet({ label: h.str(p + L.label), type: h.u32(p + L.type) === E.QueryType.Occlusion ? 'occlusion' : 'timestamp', count: h.u32(p + L.count) }));
		},
		wgpuQuerySetRelease(q) { h.release(q); },
		wgpuQuerySetDestroy(q) { T(q).destroy(); },
		wgpuQuerySetGetCount(q) { return T(q).count; },
		wgpuDeviceCreateTexture(dev, p) {
			const L = h.L.TextureDescriptor;
			const n = h.u32(p + L.viewFormatCount);
			const vp = h.u32(p + L.viewFormats);
			const viewFormats = [];
			for (let i = 0; i < n; i++) viewFormats.push(en('TextureFormat', h.u32(vp + 4 * i)));
			return h.add(T(dev).createTexture({
				label: h.str(p + L.label),
				usage: h.u64(p + L.usage) & 0x1f,
				dimension: en('TextureDimension', h.u32(p + L.dimension)),
				size: h.extent(p + L.size),
				format: en('TextureFormat', h.u32(p + L.format)),
				mipLevelCount: h.u32(p + L.mipLevelCount) || 1,
				sampleCount: h.u32(p + L.sampleCount) || 1,
				viewFormats,
			}));
		},
		wgpuDeviceCreateSampler(dev, p) {
			const L = h.L.SamplerDescriptor;
			return h.add(T(dev).createSampler({
				label: h.str(p + L.label),
				addressModeU: en('AddressMode', h.u32(p + L.addressModeU)),
				addressModeV: en('AddressMode', h.u32(p + L.addressModeV)),
				addressModeW: en('AddressMode', h.u32(p + L.addressModeW)),
				magFilter: en('FilterMode', h.u32(p + L.magFilter)),
				minFilter: en('FilterMode', h.u32(p + L.minFilter)),
				mipmapFilter: en('MipmapFilterMode', h.u32(p + L.mipmapFilter)),
				lodMinClamp: h.f32(p + L.lodMinClamp),
				lodMaxClamp: h.f32(p + L.lodMaxClamp),
				compare: en('CompareFunction', h.u32(p + L.compare)),
				maxAnisotropy: h.u16(p + L.maxAnisotropy) || 1,
			}));
		},
		wgpuDeviceCreateShaderModule(dev, p) {
			const L = h.L.ShaderModuleDescriptor;
			const C = h.L.ChainedStruct;
			let code;
			for (let c = h.u32(p + L.nextInChain); c; c = h.u32(c + C.next)) {
				if (h.u32(c + C.sType) === E.SType.ShaderSourceWGSL) code = h.str(c + h.L.ShaderSourceWGSL.code);
			}
			if (code === undefined) throw new Error('wgz: shader module without a WGSL source chain entry');
			return h.add(T(dev).createShaderModule({ label: h.str(p + L.label), code }));
		},
		wgpuDeviceCreateBindGroupLayout(dev, p) {
			const L = h.L.BindGroupLayoutDescriptor;
			const EL = h.L.BindGroupLayoutEntry;
			const n = h.u32(p + L.entryCount);
			const ep = h.u32(p + L.entries);
			const entries = [];
			for (let i = 0; i < n; i++) {
				const e = ep + i * EL.$size;
				const ent = { binding: h.u32(e + EL.binding), visibility: h.u64(e + EL.visibility) & 7 };
				const b = e + EL.buffer, BL = h.L.BufferBindingLayout;
				const bt = h.u32(b + BL.type);
				if (bt !== 0) ent.buffer = { type: en('BufferBindingType', bt) ?? 'uniform', hasDynamicOffset: h.bool(b + BL.hasDynamicOffset), minBindingSize: h.u64(b + BL.minBindingSize) };
				const s = e + EL.sampler, SL = h.L.SamplerBindingLayout;
				const st = h.u32(s + SL.type);
				if (st !== 0) ent.sampler = { type: en('SamplerBindingType', st) ?? 'filtering' };
				const t = e + EL.texture, TL = h.L.TextureBindingLayout;
				const tt = h.u32(t + TL.sampleType);
				if (tt !== 0) ent.texture = { sampleType: en('TextureSampleType', tt) ?? 'float', viewDimension: en('TextureViewDimension', h.u32(t + TL.viewDimension)) ?? '2d', multisampled: h.bool(t + TL.multisampled) };
				const x = e + EL.storageTexture, XL = h.L.StorageTextureBindingLayout;
				const xa = h.u32(x + XL.access);
				if (xa !== 0) ent.storageTexture = { access: en('StorageTextureAccess', xa) ?? 'write-only', format: en('TextureFormat', h.u32(x + XL.format)), viewDimension: en('TextureViewDimension', h.u32(x + XL.viewDimension)) ?? '2d' };
				entries.push(ent);
			}
			return h.add(T(dev).createBindGroupLayout({ label: h.str(p + L.label), entries }));
		},
		wgpuDeviceCreateBindGroup(dev, p) {
			const L = h.L.BindGroupDescriptor;
			const EL = h.L.BindGroupEntry;
			const n = h.u32(p + L.entryCount);
			const ep = h.u32(p + L.entries);
			const entries = [];
			for (let i = 0; i < n; i++) {
				const e = ep + i * EL.$size;
				const buffer = h.u32(e + EL.buffer), sampler = h.u32(e + EL.sampler), view = h.u32(e + EL.textureView);
				let resource;
				if (buffer) resource = { buffer: T(buffer), offset: h.u64(e + EL.offset), size: h.size64(e + EL.size) };
				else if (sampler) resource = T(sampler);
				else resource = T(view);
				entries.push({ binding: h.u32(e + EL.binding), resource });
			}
			return h.add(T(dev).createBindGroup({ label: h.str(p + L.label), layout: T(h.u32(p + L.layout)), entries }));
		},
		wgpuDeviceCreatePipelineLayout(dev, p) {
			const L = h.L.PipelineLayoutDescriptor;
			const n = h.u32(p + L.bindGroupLayoutCount);
			const lp = h.u32(p + L.bindGroupLayouts);
			const layouts = [];
			for (let i = 0; i < n; i++) layouts.push(T(h.u32(lp + 4 * i)));
			const desc = { label: h.str(p + L.label), bindGroupLayouts: layouts };
			const immediateSize = h.u32(p + L.immediateSize);
			if (immediateSize) desc.immediateSize = immediateSize;
			return h.add(T(dev).createPipelineLayout(desc));
		},
		wgpuDeviceCreateRenderPipeline(dev, p) {
			const L = h.L.RenderPipelineDescriptor;
			// vertex
			const vp = p + L.vertex, VL = h.L.VertexState;
			const vertex = h.stageDesc(vp, VL);
			const nb = h.u32(vp + VL.bufferCount), bp = h.u32(vp + VL.buffers), BL = h.L.VertexBufferLayout, AL = h.L.VertexAttribute;
			vertex.buffers = [];
			for (let i = 0; i < nb; i++) {
				const b = bp + i * BL.$size;
				const na = h.u32(b + BL.attributeCount), ap = h.u32(b + BL.attributes);
				const attributes = [];
				for (let j = 0; j < na; j++) {
					const a = ap + j * AL.$size;
					attributes.push({ format: en('VertexFormat', h.u32(a + AL.format)), offset: h.u64(a + AL.offset), shaderLocation: h.u32(a + AL.shaderLocation) });
				}
				vertex.buffers.push({ arrayStride: h.u64(b + BL.arrayStride), stepMode: en('VertexStepMode', h.u32(b + BL.stepMode)), attributes });
			}
			// primitive
			const pp = p + L.primitive, PL = h.L.PrimitiveState;
			const primitive = {
				topology: en('PrimitiveTopology', h.u32(pp + PL.topology)),
				stripIndexFormat: en('IndexFormat', h.u32(pp + PL.stripIndexFormat)),
				frontFace: en('FrontFace', h.u32(pp + PL.frontFace)),
				cullMode: en('CullMode', h.u32(pp + PL.cullMode)),
			};
			if (h.bool(pp + PL.unclippedDepth)) primitive.unclippedDepth = true;
			// depth/stencil
			let depthStencil;
			const dp = h.u32(p + L.depthStencil);
			if (dp) {
				const D = h.L.DepthStencilState;
				depthStencil = {
					format: en('TextureFormat', h.u32(dp + D.format)),
					depthWriteEnabled: h.optBool(h.u32(dp + D.depthWriteEnabled)),
					depthCompare: en('CompareFunction', h.u32(dp + D.depthCompare)),
					stencilFront: h.stencilFace(dp + D.stencilFront),
					stencilBack: h.stencilFace(dp + D.stencilBack),
					stencilReadMask: h.u32(dp + D.stencilReadMask),
					stencilWriteMask: h.u32(dp + D.stencilWriteMask),
					depthBias: h.i32(dp + D.depthBias),
					depthBiasSlopeScale: h.f32(dp + D.depthBiasSlopeScale),
					depthBiasClamp: h.f32(dp + D.depthBiasClamp),
				};
			}
			// multisample
			const mp = p + L.multisample, ML = h.L.MultisampleState;
			const multisample = { count: h.u32(mp + ML.count) || 1, mask: h.u32(mp + ML.mask), alphaToCoverageEnabled: h.bool(mp + ML.alphaToCoverageEnabled) };
			// fragment
			let fragment;
			const fp = h.u32(p + L.fragment);
			if (fp) {
				const FL = h.L.FragmentState, CL = h.L.ColorTargetState, BS = h.L.BlendState;
				fragment = h.stageDesc(fp, FL);
				const nt = h.u32(fp + FL.targetCount), tp = h.u32(fp + FL.targets);
				fragment.targets = [];
				for (let i = 0; i < nt; i++) {
					const t = tp + i * CL.$size;
					const fmt = h.u32(t + CL.format);
					if (fmt === 0) { fragment.targets.push(null); continue; }
					const target = { format: en('TextureFormat', fmt), writeMask: h.u64(t + CL.writeMask) & 0xf };
					const bl = h.u32(t + CL.blend);
					if (bl) target.blend = { color: h.blendComponent(bl + BS.color), alpha: h.blendComponent(bl + BS.alpha) };
					fragment.targets.push(target);
				}
			}
			const layout = h.u32(p + L.layout);
			return h.add(T(dev).createRenderPipeline({
				label: h.str(p + L.label),
				layout: layout ? T(layout) : 'auto',
				vertex, primitive, depthStencil, multisample, fragment,
			}));
		},
		wgpuDeviceCreateComputePipeline(dev, p) {
			const L = h.L.ComputePipelineDescriptor;
			const layout = h.u32(p + L.layout);
			return h.add(T(dev).createComputePipeline({
				label: h.str(p + L.label),
				layout: layout ? T(layout) : 'auto',
				compute: h.stageDesc(p + L.compute, h.L.ComputeState),
			}));
		},
		wgpuDeviceCreateCommandEncoder(dev, p) {
			return h.add(T(dev).createCommandEncoder({ label: p ? h.str(p + h.L.CommandEncoderDescriptor.label) : undefined }));
		},

		// ---------------------------------------------------------- queue
		wgpuQueueRelease(q) { h.release(q); },
		wgpuQueueSubmit(q, n, p) {
			const bufs = [];
			for (let i = 0; i < n; i++) bufs.push(T(h.u32(p + 4 * i)));
			T(q).submit(bufs);
		},
		wgpuQueueWriteBuffer(q, buf, offset, data, size) {
			data >>>= 0; size >>>= 0;
			T(q).writeBuffer(T(buf), Number(offset), new Uint8Array(h.memory.buffer, data, size));
		},
		wgpuQueueWriteTexture(q, dest, data, size, layout, extent) {
			data >>>= 0; size >>>= 0;
			T(q).writeTexture(h.texelCopyTexture(dest), new Uint8Array(h.memory.buffer, data, size), h.texelCopyLayout(layout), h.extent(extent));
		},

		// ---------------------------------------------------------- buffer
		wgpuBufferRelease(b) { h.release(b); },
		wgpuBufferDestroy(b) {
			const buf = T(b);
			const st = h.maps.get(buf);
			if (st) { for (const r of st.ranges) h.free(r.ptr); h.maps.delete(buf); }
			buf.destroy();
		},
		wgpuBufferGetSize(b) { return BigInt(T(b).size); },
		wgpuBufferMapAsync(b, mode, offset, size, info) {
			const buf = T(b);
			const flags = Number(BigInt.asUintN(32, mode)) & 3;
			offset >>>= 0; size >>>= 0; // wasm i32 params arrive signed
			const sz = size === U32_MAX ? undefined : size;
			const cb = h.cbInfo('BufferMapCallbackInfo', info);
			const S = E.MapAsyncStatus;
			buf.mapAsync(flags, offset, sz).then(
				() => {
					h.maps.set(buf, { mode: flags, offset, size: sz ?? buf.size - offset, ranges: [] });
					h.fire(cb, [S.Success], '');
				},
				(e) => h.fire(cb, [S.Error], String(e && e.message || e)));
			return 0n;
		},
		wgpuBufferGetMappedRange(b, offset, size) { return h.mappedRange(T(b), offset, size); },
		wgpuBufferGetConstMappedRange(b, offset, size) { return h.mappedRange(T(b), offset, size); },
		wgpuBufferUnmap(b) {
			const buf = T(b);
			const st = h.maps.get(buf);
			if (st) {
				for (const r of st.ranges) {
					if (st.mode & 2) new Uint8Array(r.ab).set(new Uint8Array(h.memory.buffer, r.ptr, r.len));
					h.free(r.ptr);
				}
				h.maps.delete(buf);
			}
			buf.unmap();
		},

		// ---------------------------------------------------------- texture / view
		wgpuTextureRelease(t) { h.release(t); },
		wgpuTextureDestroy(t) { T(t).destroy(); },
		wgpuTextureGetWidth(t) { return T(t).width; },
		wgpuTextureGetHeight(t) { return T(t).height; },
		wgpuTextureGetFormat(t) { return rev.TextureFormat.get(T(t).format) ?? 0; },
		wgpuTextureCreateView(t, p) {
			if (!p) return h.add(T(t).createView());
			const L = h.L.TextureViewDescriptor;
			const mips = h.u32(p + L.mipLevelCount), layers = h.u32(p + L.arrayLayerCount);
			const usage = h.u64(p + L.usage) & 0x1f;
			const d = {
				label: h.str(p + L.label),
				format: en('TextureFormat', h.u32(p + L.format)),
				dimension: en('TextureViewDimension', h.u32(p + L.dimension)),
				baseMipLevel: h.u32(p + L.baseMipLevel),
				mipLevelCount: mips === U32_MAX ? undefined : mips,
				baseArrayLayer: h.u32(p + L.baseArrayLayer),
				arrayLayerCount: layers === U32_MAX ? undefined : layers,
				aspect: en('TextureAspect', h.u32(p + L.aspect)),
			};
			if (usage) d.usage = usage;
			return h.add(T(t).createView(d));
		},
		wgpuTextureViewRelease(v) { h.release(v); },

		// ---------------------------------------------------------- misc object releases
		wgpuSamplerRelease(x) { h.release(x); },
		wgpuShaderModuleRelease(x) { h.release(x); },
		wgpuBindGroupLayoutRelease(x) { h.release(x); },
		wgpuBindGroupRelease(x) { h.release(x); },
		wgpuPipelineLayoutRelease(x) { h.release(x); },
		wgpuRenderPipelineRelease(x) { h.release(x); },
		wgpuComputePipelineRelease(x) { h.release(x); },
		wgpuCommandBufferRelease(x) { h.release(x); },
		wgpuCommandEncoderRelease(x) { h.release(x); },
		wgpuRenderPassEncoderRelease(x) { h.release(x); },
		wgpuComputePassEncoderRelease(x) { h.release(x); },
		wgpuRenderPipelineGetBindGroupLayout(p, i) { return h.add(T(p).getBindGroupLayout(i)); },
		wgpuComputePipelineGetBindGroupLayout(p, i) { return h.add(T(p).getBindGroupLayout(i)); },

		// ---------------------------------------------------------- command encoding
		wgpuCommandEncoderFinish(e, p) {
			return h.add(T(e).finish({ label: p ? h.str(p + h.L.CommandEncoderDescriptor.label) : undefined }));
		},
		wgpuCommandEncoderBeginRenderPass(e, p) {
			const L = h.L.RenderPassDescriptor;
			const CL = h.L.RenderPassColorAttachment;
			const n = h.u32(p + L.colorAttachmentCount), cp = h.u32(p + L.colorAttachments);
			const colorAttachments = [];
			for (let i = 0; i < n; i++) {
				const a = cp + i * CL.$size;
				const view = h.u32(a + CL.view);
				if (!view) { colorAttachments.push(null); continue; }
				const slice = h.u32(a + CL.depthSlice), resolve = h.u32(a + CL.resolveTarget);
				const cv = a + CL.clearValue, V = h.L.Color;
				colorAttachments.push({
					view: T(view),
					depthSlice: slice === U32_MAX ? undefined : slice,
					resolveTarget: resolve ? T(resolve) : undefined,
					loadOp: en('LoadOp', h.u32(a + CL.loadOp)),
					storeOp: en('StoreOp', h.u32(a + CL.storeOp)),
					clearValue: { r: h.f64(cv + V.r), g: h.f64(cv + V.g), b: h.f64(cv + V.b), a: h.f64(cv + V.a) },
				});
			}
			const desc = { label: h.str(p + L.label), colorAttachments };
			const dp = h.u32(p + L.depthStencilAttachment);
			if (dp) {
				const D = h.L.RenderPassDepthStencilAttachment;
				const dro = h.bool(dp + D.depthReadOnly), sro = h.bool(dp + D.stencilReadOnly);
				const ds = { view: T(h.u32(dp + D.view)) };
				if (dro) ds.depthReadOnly = true;
				else { ds.depthLoadOp = en('LoadOp', h.u32(dp + D.depthLoadOp)); ds.depthStoreOp = en('StoreOp', h.u32(dp + D.depthStoreOp)); ds.depthClearValue = h.f32(dp + D.depthClearValue); }
				if (sro) ds.stencilReadOnly = true;
				else { ds.stencilLoadOp = en('LoadOp', h.u32(dp + D.stencilLoadOp)); ds.stencilStoreOp = en('StoreOp', h.u32(dp + D.stencilStoreOp)); ds.stencilClearValue = h.u32(dp + D.stencilClearValue); }
				desc.depthStencilAttachment = ds;
			}
			const tw = h.passTimestampWrites(h.u32(p + L.timestampWrites));
			if (tw) desc.timestampWrites = tw;
			const oq = h.u32(p + L.occlusionQuerySet);
			if (oq) desc.occlusionQuerySet = T(oq);
			return h.add(T(e).beginRenderPass(desc));
		},
		wgpuCommandEncoderBeginComputePass(e, p) {
			if (!p) return h.add(T(e).beginComputePass({}));
			const L = h.L.ComputePassDescriptor;
			const desc = { label: h.str(p + L.label) };
			const tw = h.passTimestampWrites(h.u32(p + L.timestampWrites));
			if (tw) desc.timestampWrites = tw;
			return h.add(T(e).beginComputePass(desc));
		},
		wgpuCommandEncoderResolveQuerySet(e, qs, first, count, dst, dstOff) {
			T(e).resolveQuerySet(T(qs), first, count, T(dst), Number(dstOff));
		},
		wgpuCommandEncoderCopyBufferToBuffer(e, src, srcOff, dst, dstOff, size) {
			T(e).copyBufferToBuffer(T(src), Number(srcOff), T(dst), Number(dstOff), Number(size));
		},
		wgpuCommandEncoderCopyBufferToTexture(e, src, dst, size) {
			T(e).copyBufferToTexture(h.texelCopyBuffer(src), h.texelCopyTexture(dst), h.extent(size));
		},
		wgpuCommandEncoderCopyTextureToBuffer(e, src, dst, size) {
			T(e).copyTextureToBuffer(h.texelCopyTexture(src), h.texelCopyBuffer(dst), h.extent(size));
		},
		wgpuCommandEncoderCopyTextureToTexture(e, src, dst, size) {
			T(e).copyTextureToTexture(h.texelCopyTexture(src), h.texelCopyTexture(dst), h.extent(size));
		},

		wgpuRenderPassEncoderEnd(p) { T(p).end(); },
		wgpuRenderPassEncoderBeginOcclusionQuery(p, index) { T(p).beginOcclusionQuery(index); },
		wgpuRenderPassEncoderEndOcclusionQuery(p) { T(p).endOcclusionQuery(); },
		wgpuRenderPassEncoderPushDebugGroup(p, label) { T(p).pushDebugGroup(h.str(label)); },
		wgpuRenderPassEncoderPopDebugGroup(p) { T(p).popDebugGroup(); },
		wgpuRenderPassEncoderSetPipeline(p, pl) { T(p).setPipeline(T(pl)); },
		wgpuRenderPassEncoderSetBindGroup(p, index, group, nDyn, dynPtr) {
			T(p).setBindGroup(index, T(group), h.dynOffsets(nDyn, dynPtr));
		},
		wgpuRenderPassEncoderSetVertexBuffer(p, slot, buf, offset, size) {
			T(p).setVertexBuffer(slot, T(buf), Number(offset), h.size64Param(size));
		},
		wgpuRenderPassEncoderSetIndexBuffer(p, buf, format, offset, size) {
			T(p).setIndexBuffer(T(buf), en('IndexFormat', format), Number(offset), h.size64Param(size));
		},
		wgpuRenderPassEncoderSetImmediates(p, offset, data, size) {
			data >>>= 0; size >>>= 0;
			T(p).setImmediates(offset, new Uint8Array(h.memory.buffer, data, size));
		},
		wgpuRenderPassEncoderSetStencilReference(p, ref) { T(p).setStencilReference(ref); },
		wgpuRenderPassEncoderSetViewport(p, x, y, w, hh, minD, maxD) { T(p).setViewport(x, y, w, hh, minD, maxD); },
		wgpuRenderPassEncoderSetScissorRect(p, x, y, w, hh) { T(p).setScissorRect(x, y, w, hh); },
		wgpuRenderPassEncoderDraw(p, vc, ic, fv, fi) { T(p).draw(vc, ic, fv, fi); },
		wgpuRenderPassEncoderDrawIndexed(p, ic, inst, fi, bv, fInst) { T(p).drawIndexed(ic, inst, fi, bv, fInst); },
		wgpuRenderPassEncoderDrawIndirect(p, buf, offset) { T(p).drawIndirect(T(buf), Number(offset)); },
		wgpuRenderPassEncoderDrawIndexedIndirect(p, buf, offset) { T(p).drawIndexedIndirect(T(buf), Number(offset)); },

		wgpuComputePassEncoderEnd(p) { T(p).end(); },
		wgpuComputePassEncoderSetPipeline(p, pl) { T(p).setPipeline(T(pl)); },
		wgpuComputePassEncoderSetBindGroup(p, index, group, nDyn, dynPtr) {
			T(p).setBindGroup(index, T(group), h.dynOffsets(nDyn, dynPtr));
		},
		wgpuComputePassEncoderSetImmediates(p, offset, data, size) {
			data >>>= 0; size >>>= 0;
			T(p).setImmediates(offset, new Uint8Array(h.memory.buffer, data, size));
		},
		wgpuComputePassEncoderDispatchWorkgroups(p, x, y, z) { T(p).dispatchWorkgroups(x, y, z); },
		wgpuComputePassEncoderDispatchWorkgroupsIndirect(p, buf, offset) { T(p).dispatchWorkgroupsIndirect(T(buf), Number(offset)); },

		// ---------------------------------------------------------- canvas surface
		wgpuSurfaceRelease(s) { h.release(s); },
		wgpuSurfaceConfigure(s, p) {
			const surf = T(s);
			const L = h.L.SurfaceConfiguration;
			const w = h.u32(p + L.width), hh = h.u32(p + L.height);
			if (w && surf.canvas.width !== w) surf.canvas.width = w;
			if (hh && surf.canvas.height !== hh) surf.canvas.height = hh;
			const n = h.u32(p + L.viewFormatCount), vp = h.u32(p + L.viewFormats);
			const viewFormats = [];
			for (let i = 0; i < n; i++) viewFormats.push(en('TextureFormat', h.u32(vp + 4 * i)));
			surf.ctx.configure({
				device: T(h.u32(p + L.device)),
				format: en('TextureFormat', h.u32(p + L.format)),
				usage: (h.u64(p + L.usage) & 0x1f) || 0x10,
				alphaMode: h.u32(p + L.alphaMode) === E.CompositeAlphaMode.Premultiplied ? 'premultiplied' : 'opaque',
				viewFormats,
			});
		},
		wgpuSurfaceGetCapabilities(s, adapter, p) {
			const L = h.L.SurfaceCapabilities;
			const pref = navigator.gpu.getPreferredCanvasFormat();
			const fmts = [pref, ...['bgra8unorm', 'rgba8unorm', 'rgba16float'].filter((f) => f !== pref)].map((f) => rev.TextureFormat.get(f));
			const arr = (vals) => { const ptr = h.exports.wgz_alloc(4 * vals.length); vals.forEach((v, i) => h.w32(ptr + 4 * i, v)); return ptr; };
			h.w64(p + L.usages, 0x1f); // copy src/dst, texture binding, storage binding, render attachment
			h.w32(p + L.formatCount, fmts.length);
			h.w32(p + L.formats, arr(fmts));
			h.w32(p + L.presentModeCount, 1);
			h.w32(p + L.presentModes, arr([E.PresentMode.Fifo]));
			h.w32(p + L.alphaModeCount, 2);
			h.w32(p + L.alphaModes, arr([E.CompositeAlphaMode.Opaque, E.CompositeAlphaMode.Premultiplied]));
			return E.Status.Success;
		},
		wgpuSurfaceCapabilitiesFreeMembers(p) {
			const L = h.L.SurfaceCapabilities;
			h.free(h.u32(p + L.formats));
			h.free(h.u32(p + L.presentModes));
			h.free(h.u32(p + L.alphaModes));
		},
		wgpuSurfaceGetCurrentTexture(s, out) {
			const surf = T(s);
			const L = h.L.SurfaceTexture;
			const S = E.SurfaceGetCurrentTextureStatus;
			if (!surf.canvas.width || !surf.canvas.height) {
				h.w32(out + L.texture, 0);
				h.w32(out + L.status, S.Error);
				return;
			}
			h.w32(out + L.texture, h.add(surf.ctx.getCurrentTexture()));
			h.w32(out + L.status, S.SuccessOptimal);
		},
		wgpuSurfacePresent(s) { return E.Status.Success; /* implicit at the end of the task */ },
	};
}

// Helpers that live on Host but need `ids`/enums; defined here to keep the class compact.
Host.prototype.size64Param = function (b) { return b === -1n || BigInt.asUintN(64, b) === U64_MAX ? undefined : Number(b); };
// Always a sequence: Chromium rejects an explicit `undefined` dynamicOffsets argument ("cannot be converted to a sequence").
Host.prototype.dynOffsets = function (n, p) {
	if (!n) return [];
	const out = [];
	for (let i = 0; i < n; i++) out.push(this.u32(p + 4 * i));
	return out;
};
Host.prototype.readLimits = function (p) {
	const L = this.L.Limits;
	const out = {};
	for (const f of Object.keys(L)) {
		if (f.startsWith('$') || f === 'nextInChain') continue;
		const sz = L.$fsz[f];
		const v = sz === 8 ? this.size64(p + L[f]) : this.u32(p + L[f]);
		if (v !== undefined && v !== U32_MAX) out[f] = v;
	}
	return out;
};
Host.prototype.writeLimits = function (lim, p) {
	const L = this.L.Limits;
	for (const f of Object.keys(L)) {
		if (f.startsWith('$') || f === 'nextInChain') continue;
		const v = lim[f];
		if (L.$fsz[f] === 8) this.w64(p + L[f], v === undefined ? U64_MAX : v);
		else this.w32(p + L[f], v === undefined ? U32_MAX : v);
	}
};
/** GetMappedRange: stages a copy of the mapped bytes in wasm memory; Unmap copies writes back. */
Host.prototype.mappedRange = function (buf, offset, size) {
	offset >>>= 0; size >>>= 0;
	const st = this.maps.get(buf);
	if (!st) return 0;
	const len = size === U32_MAX ? st.offset + st.size - offset : size;
	if (offset < st.offset || offset + len > st.offset + st.size) return 0;
	for (const r of st.ranges) if (r.offset === offset && r.len === len) return r.ptr;
	const ab = buf.getMappedRange(offset, len);
	const ptr = this.exports.wgz_alloc(len);
	if (!ptr) return 0;
	this.u8.set(new Uint8Array(ab), ptr);
	st.ranges.push({ offset, len, ptr, ab });
	return ptr;
};

// ---------------------------------------------------------------- keyboard and text helpers

/**
 * DOM `KeyboardEvent.code` of every `wgz.input.Key`, indexed by the enum's ordinal (index 0 is `unidentified`).
 * `web/test/input.test.mjs` compares it with the names printed from `src/input/input.zig` (`zig build web-test`), so edit
 * the two together.
 */
export const KEY_CODES = [
	'', 'KeyA', 'KeyB', 'KeyC', 'KeyD', 'KeyE', 'KeyF', 'KeyG',
	'KeyH', 'KeyI', 'KeyJ', 'KeyK', 'KeyL', 'KeyM', 'KeyN', 'KeyO',
	'KeyP', 'KeyQ', 'KeyR', 'KeyS', 'KeyT', 'KeyU', 'KeyV', 'KeyW',
	'KeyX', 'KeyY', 'KeyZ', 'Digit0', 'Digit1', 'Digit2', 'Digit3', 'Digit4',
	'Digit5', 'Digit6', 'Digit7', 'Digit8', 'Digit9', 'F1', 'F2', 'F3',
	'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11',
	'F12', 'Enter', 'Escape', 'Backspace', 'Tab', 'Space', 'Minus', 'Equal',
	'BracketLeft', 'BracketRight', 'Backslash', 'Semicolon', 'Quote', 'Backquote', 'Comma', 'Period',
	'Slash', 'IntlBackslash', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End',
	'PageUp', 'PageDown', 'Insert', 'Delete', 'ShiftLeft', 'ShiftRight', 'ControlLeft', 'ControlRight',
	'AltLeft', 'AltRight', 'MetaLeft', 'MetaRight', 'ContextMenu', 'CapsLock', 'NumLock', 'ScrollLock',
	'Pause', 'PrintScreen', 'Numpad0', 'Numpad1', 'Numpad2', 'Numpad3', 'Numpad4', 'Numpad5',
	'Numpad6', 'Numpad7', 'Numpad8', 'Numpad9', 'NumpadAdd', 'NumpadSubtract', 'NumpadMultiply', 'NumpadDivide',
	'NumpadDecimal', 'NumpadEnter', 'NumpadEqual', 'IntlRo', 'IntlYen', 'Convert', 'NonConvert', 'KanaMode',
	'NumpadComma', 'BrowserBack',
];

const KEY_ORDINALS = new Map(KEY_CODES.map((c, i) => [c, i]));
// Firefox before 118 reported the Windows/Command key as OSLeft/OSRight.
KEY_ORDINALS.set('OSLeft', KEY_ORDINALS.get('MetaLeft'));
KEY_ORDINALS.set('OSRight', KEY_ORDINALS.get('MetaRight'));

/**
 * The DOM code for a Zig `input.Key` tag name (`bracket_left` -> `BracketLeft`, `a` -> `KeyA`). Used by the table test.
 * @param {string} tag
 * @returns {string}
 */
export function tagToCode(tag) {
	if (/^[a-z]$/.test(tag)) return 'Key' + tag.toUpperCase();
	return tag.split('_').map((p) => p[0].toUpperCase() + p.slice(1)).join('');
}

/**
 * The `wgz.input.Key` ordinal for a `KeyboardEvent.code`; 0 (`unidentified`) for unknown or empty codes.
 * @param {string} code
 * @returns {number}
 */
export function keyOrdinal(code) {
	return KEY_ORDINALS.get(code) ?? 0;
}

/**
 * Packs a keyboard event's modifiers into the `wgz.input.Mods` bits: shift 1, ctrl 2, alt 4, super (Meta) 8, caps 16.
 * @param {{shiftKey:boolean, ctrlKey:boolean, altKey:boolean, metaKey:boolean, getModifierState(name:string):boolean}} e
 * @returns {number}
 */
export function packMods(e) {
	return (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0) | (e.metaKey ? 8 : 0) | (e.getModifierState('CapsLock') ? 16 : 0);
}

/**
 * The codepoint a `KeyboardEvent.key` value types: the one scalar of a single-character key (`'a'`, `'A'`, `'!'`, `' '`,
 * `'\u00e9'`, an astral character), 0 for a name (`'Enter'`, `'ArrowLeft'`, `'Shift'`, `'Dead'`, `'Process'`,
 * `'Unidentified'`), for several characters, for a control character and for anything missing. The DOM reports the base
 * character while Ctrl is held, which is what `KeyEvent.char` documents.
 * @param {string|undefined} key
 * @returns {number}
 */
export function keyChar(key) {
	if (typeof key !== 'string') return 0;
	const cp = key.codePointAt(0);
	if (cp === undefined || key.length !== (cp > 0xffff ? 2 : 1)) return 0;
	return isTextCodepoint(cp) ? cp : 0;
}

/**
 * True for the codepoints text input may deliver: Unicode scalar values that are not control characters
 * (below 0x20, 0x7F, 0x80-0x9F). Mirrors `input.isTextCodepoint`.
 * @param {number} cp
 * @returns {boolean}
 */
export function isTextCodepoint(cp) {
	if (cp < 0x20 || (cp >= 0x7f && cp <= 0x9f)) return false;
	return cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff);
}

/**
 * Splits committed text into codepoints, dropping control characters and unpaired surrogates.
 * @param {string|null|undefined} str
 * @returns {number[]}
 */
export function textCodepoints(str) {
	const out = [];
	for (const ch of str || '') {
		const cp = ch.codePointAt(0);
		if (isTextCodepoint(cp)) out.push(cp);
	}
	return out;
}

/**
 * A DOM wheel event as notches with the Win32 sign (positive dy = away from the user, so `deltaY` negated) and the wgz
 * `wheelUnit` of how the browser reported it: `deltaMode` pixel (100 per notch) is smooth; line (3 per notch) and page (1)
 * are notches. An unknown `deltaMode` is read as pixels.
 * @param {{deltaMode:number, deltaX:number, deltaY:number}} e
 * @returns {{dx:number, dy:number, unit:number}}
 */
export function wheelFromDom(e) {
	const mode = e.deltaMode;
	const [k, unit] = mode === 1 ? [3, wheelUnit.notch] : mode === 2 ? [1, wheelUnit.notch] : [100, wheelUnit.smooth];
	return { dx: e.deltaX / k, dy: -e.deltaY / k, unit };
}

const PREVENT_KEYS = new Set(['Space', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Tab', 'Backspace', 'PageUp', 'PageDown', 'Home', 'End']);

/**
 * Whether a keydown should be cancelled so the page does not scroll, tab away, navigate back and so on: Space, arrows,
 * Tab, Backspace, PageUp/Down, Home/End and F1-F12 except F5 and F12. Ctrl/Meta combinations are browser shortcuts and are
 * left alone. In the text-input textarea Space must still type, and nothing is cancelled during IME composition.
 * @param {{code:string, ctrlKey:boolean, metaKey:boolean, isComposing:boolean, keyCode:number}} e
 * @param {boolean} inTextarea  The event came from the hidden textarea rather than the canvas.
 * @returns {boolean}
 */
export function shouldPreventDefault(e, inTextarea) {
	if (e.ctrlKey || e.metaKey || e.isComposing || e.keyCode === 229) return false;
	if (inTextarea && e.code === 'Space') return false;
	if (PREVENT_KEYS.has(e.code)) return true;
	return /^F([1-9]|1[0-2])$/.test(e.code) && e.code !== 'F5' && e.code !== 'F12';
}

/**
 * Converts a caret box in physical canvas pixels (the `rect` of `setTextInput`) to viewport CSS pixels using the canvas's
 * client rect, i.e. through whatever scale the canvas is displayed at (devicePixelRatio and CSS stretching). Width and
 * height are at least 1 CSS px so the textarea stays focusable.
 * @param {{x:number, y:number, width:number, height:number}} rect
 * @param {{left:number, top:number, width:number, height:number}} client  `canvas.getBoundingClientRect()`
 * @param {number} canvasW  `canvas.width`
 * @param {number} canvasH  `canvas.height`
 * @returns {{left:number, top:number, width:number, height:number}}
 */
export function caretCssRect(rect, client, canvasW, canvasH) {
	const sx = canvasW > 0 ? client.width / canvasW : 1;
	const sy = canvasH > 0 ? client.height / canvasH : 1;
	return { left: client.left + rect.x * sx, top: client.top + rect.y * sy, width: Math.max(1, rect.width * sx), height: Math.max(1, rect.height * sy) };
}

/**
 * The cursor range of a composition for `wgz_web_preedit`: the textarea's selection as UTF-8 byte offsets into its value,
 * which holds only the composition. `U32_MAX` for both means no cursor (the selection is unavailable).
 * @param {string} value  The textarea's value (UTF-16).
 * @param {number} selStart  `selectionStart`, in UTF-16 units.
 * @param {number} selEnd  `selectionEnd`, in UTF-16 units.
 * @returns {[number, number]}
 */
export function preeditCursor(value, selStart, selEnd) {
	if (typeof selStart !== 'number' || typeof selEnd !== 'number' || Number.isNaN(selStart) || Number.isNaN(selEnd)) return [U32_MAX, U32_MAX];
	const at = (i) => enc.encode(value.slice(0, Math.min(value.length, Math.max(0, i)))).length;
	return [at(selStart), at(selEnd)];
}

/**
 * One step of the focus tracker for the canvas + textarea pair: `focusin` on either gains focus, `focusout` loses it
 * unless focus is moving to the other half of the pair, so `focus` events fire once per real change.
 * @param {boolean} focused  Current state.
 * @param {'focusin'|'focusout'} type
 * @param {boolean} relatedIsOurs  The event's relatedTarget is the canvas or the textarea.
 * @returns {{focused:boolean, emit:boolean}}  `emit` is true when a `focus` event should be sent (with `focused`).
 */
export function focusStep(focused, type, relatedIsOurs) {
	if (type === 'focusin') return { focused: true, emit: !focused };
	if (relatedIsOurs) return { focused, emit: false };
	return { focused: false, emit: focused };
}

const TEXTAREA_STYLE = 'position:fixed;left:-9999px;top:0;width:1px;height:1px;margin:0;padding:0;border:0;outline:0;opacity:0;' +
	'resize:none;overflow:hidden;background:transparent;color:transparent;caret-color:transparent;pointer-events:none;font-size:16px;z-index:-1';

/**
 * The hidden `<textarea>` that receives committed text and IME composition for a canvas. It sits off screen until text
 * input is on, then at the caret box so the browser's IME popup appears there. Created next to the canvas.
 * @param {HTMLCanvasElement} canvas
 * @param {(cp:number)=>void} sendText  Called once per committed codepoint.
 * @param {((text:string, cursorStart:number, cursorEnd:number)=>void)|null} [sendPreedit]  The consumer's opt-in to the
 *   composition in progress: called with its whole text and cursor range on every update, and with `''` (cursor `U32_MAX`)
 *   when it ends or is cancelled, always before the commit's text. Null: composition delivers nothing.
 * @returns {{el:HTMLTextAreaElement, set(enabled:boolean, rect:{x:number,y:number,width:number,height:number}):void, cancel():void, isOn():boolean, destroy():void}}
 */
export function makeTextInput(canvas, sendText, sendPreedit = null) {
	const doc = canvas.ownerDocument;
	const ta = doc.createElement('textarea');
	ta.setAttribute('style', TEXTAREA_STYLE);
	ta.tabIndex = -1;
	ta.setAttribute('aria-hidden', 'true');
	ta.setAttribute('autocomplete', 'off');
	ta.setAttribute('autocorrect', 'off');
	ta.setAttribute('autocapitalize', 'off');
	ta.spellcheck = false;
	canvas.insertAdjacentElement('afterend', ta);
	let on = false;
	const commit = () => {
		const v = ta.value;
		ta.value = '';
		if (on) for (const cp of textCodepoints(v)) sendText(cp);
	};
	// Plain typing, paste and dead keys land in `input`; IME results arrive with compositionend (and, in Chromium, an
	// `input` with isComposing true just before it, which is ignored here). Each commit clears the textarea, so a browser
	// that fires both after the composition ends cannot deliver the text twice.
	// With the preedit opt-in, each `input` of a composition (the textarea then holds only the composition) is reported
	// whole; the end clears it before the commit.
	let composing = false;
	// `cancel` ends a composition by emptying the textarea. Chromium then ends it silently; a browser that still fires
	// `compositionend` for it (or an `input` of it first) has its data swallowed, until a new composition starts or plain
	// typing arrives.
	let inComposition = false;
	let swallow = false;
	const reportPreedit = () => {
		const v = ta.value;
		composing = v !== '';
		sendPreedit(v, ...(composing ? preeditCursor(v, ta.selectionStart, ta.selectionEnd) : [U32_MAX, U32_MAX]));
	};
	const clearPreedit = () => {
		if (!composing) return;
		composing = false;
		sendPreedit('', U32_MAX, U32_MAX);
	};
	const onInput = (e) => {
		if (!e.isComposing) {
			swallow = false;
			commit();
		} else if (sendPreedit && on && !swallow) reportPreedit();
	};
	const onCompStart = () => {
		inComposition = true;
		swallow = false;
	};
	const onCompEnd = () => {
		inComposition = false;
		if (sendPreedit) clearPreedit();
		if (swallow) {
			swallow = false;
			ta.value = '';
			return;
		}
		commit();
	};
	ta.addEventListener('input', onInput);
	ta.addEventListener('compositionstart', onCompStart);
	ta.addEventListener('compositionend', onCompEnd);
	return {
		el: ta,
		isOn: () => on,
		set(enabled, rect) {
			on = enabled;
			if (enabled) {
				const css = caretCssRect(rect, canvas.getBoundingClientRect(), canvas.width, canvas.height);
				ta.style.left = css.left + 'px';
				ta.style.top = css.top + 'px';
				ta.style.width = css.width + 'px';
				ta.style.height = css.height + 'px';
				if (doc.activeElement !== ta) ta.focus({ preventScroll: true });
			} else {
				if (sendPreedit) clearPreedit();
				ta.value = '';
				ta.style.left = '-9999px';
				if (doc.activeElement === ta) canvas.focus({ preventScroll: true });
			}
		},
		// Ends the composition in progress without its text: the textarea is emptied (focus and text input stay), what the
		// browser still delivers for that composition is swallowed, and a preedit showing is cleared once. Nothing while off.
		cancel() {
			if (!on) return;
			if (inComposition) swallow = true;
			inComposition = false;
			ta.value = '';
			if (sendPreedit) clearPreedit();
		},
		destroy() {
			ta.removeEventListener('input', onInput);
			ta.removeEventListener('compositionstart', onCompStart);
			ta.removeEventListener('compositionend', onCompEnd);
			ta.remove();
		},
	};
}

// ---------------------------------------------------------------- app imports

/**
 * Creates the context handed to an app's `imports` function. `memory()` and `instance()` throw until `bind`
 * is called with the instantiated module.
 * @returns {{ctx: {memory(): WebAssembly.Memory, instance(): WebAssembly.Instance}, bind(instance: WebAssembly.Instance): void}}
 */
export function makeImportContext() {
	let instance = null;
	const need = () => {
		if (!instance) throw new Error('wgz: the wasm module is not instantiated yet (memory()/instance() are usable only from inside an import call)');
		return instance;
	};
	return {
		ctx: { memory: () => need().exports.memory, instance: need },
		bind(i) { instance = i; },
	};
}

/**
 * Merges an app's import functions into wgz's `env` imports.
 * @param {object} wgzImports  wgz's own imports (not mutated).
 * @param {((ctx: object) => object)|undefined} appImports  The app's `imports` option; undefined returns `wgzImports` as is.
 * @param {object} ctx  Passed to `appImports`.
 * @returns {object} A new object holding both sets.
 * @throws {Error} If `appImports` is not a function or returns a non-object, a value is not a function, or a name collides with a wgz import.
 */
export function mergeImports(wgzImports, appImports, ctx) {
	if (appImports === undefined || appImports === null) return wgzImports;
	if (typeof appImports !== 'function') throw new Error('wgz: the imports option must be a function (ctx) => object');
	const app = appImports(ctx);
	if (!app || typeof app !== 'object') throw new Error('wgz: the imports function must return an object of functions');
	const bad = Object.keys(app).filter((k) => typeof app[k] !== 'function');
	if (bad.length) throw new Error(`wgz: app imports must be functions, not: ${bad.join(', ')}`);
	const clash = Object.keys(app).filter((k) => Object.hasOwn(wgzImports, k));
	if (clash.length) throw new Error(`wgz: app imports collide with wgz imports: ${clash.join(', ')}`);
	return { ...wgzImports, ...app };
}

// ---------------------------------------------------------------- frame scheduling

/** `wgz_web_frame` answers (src/tick.zig `TickResult`): draw now, stop scheduling until a wake, keep scheduling without drawing. */
export const FRAME_RENDER = 0, FRAME_IDLE = 1, FRAME_POLL = 2;

/**
 * The requestAnimationFrame loop with idle gating. `run(ms)` makes one frame and returns its answer word; the loop schedules
 * the next frame unless the answer was `FRAME_IDLE`. `wake()` schedules a frame when none is pending (any number of wakes
 * before it runs schedule one), including from inside `run`, so a wake during the frame that answers idle is never lost.
 * `manual` makes `start` and `wake` no-ops (the host steps the wasm itself).
 * @param {{raf:(cb:(ms:number)=>void)=>any, caf:(id:any)=>void, run:(ms:number)=>number, manual?:boolean}} o
 */
export function createFrameScheduler(o) {
	let id = null, stopped = false;
	const schedule = () => {
		if (o.manual || stopped || id !== null) return;
		id = o.raf(tick);
	};
	const tick = (ms) => {
		id = null;
		if (stopped) return;
		const answer = o.run(ms);
		if (answer !== FRAME_IDLE) schedule();
	};
	return {
		start: schedule,
		wake: schedule,
		stop() { stopped = true; if (id !== null) o.caf(id); id = null; },
		isScheduled: () => id !== null,
	};
}

// ---------------------------------------------------------------- public API

/**
 * Acquires the GPU, instantiates the wasm and starts the frame loop.
 *
 * @param {object} o
 * @param {string|URL|Response|BufferSource} o.wasm  The wgz-based module (URL, Response promise, or bytes).
 * @param {HTMLCanvasElement} o.canvas  Must be sized by CSS (e.g. width/height 100%); its backing store follows its CSS size x devicePixelRatio.
 * @param {(level:number, msg:string)=>void} [o.log]  Receives wasm and shim log lines (0 error, 1 warn, 2 info, 3 debug); also goes to console.
 * @param {GPURequestAdapterOptions} [o.adapterOptions]
 * @param {string[]} [o.requiredFeatures]  Device creation fails if the adapter lacks any.
 * @param {string[]} [o.optionalFeatures]  Enabled when the adapter has them.
 * @param {(ms:number)=>void} [o.onFrame]  Called right after each `wgz_web_frame` on the same requestAnimationFrame (one loop for the app's JS-side pumps).
 * @param {object} [o.requiredLimits]
 * @param {(ctx:{memory():WebAssembly.Memory, instance():WebAssembly.Instance})=>Object<string,Function>} [o.imports]  The app's own wasm imports, merged into the "env" module and called once before instantiation. `ctx.memory()` / `ctx.instance()` work inside the returned functions (including during the app's `init`) but throw before instantiation. A name that collides with a wgz import, or a non-function value, makes `start` throw before instantiating.
 * @param {boolean} [o.preedit]  Opt in (needs `keyboard`) to the IME composition in progress as `InputEvent.preedit`, for an app that draws it: the whole composition text and cursor range on every update, an empty one when it ends or is cancelled, before the commit's `text`. Default false: no `preedit` events. The browser's own candidate popup still shows; the textarea is invisible either way.
 * @param {boolean} [o.keyboard]  Opt in to keyboard handling (default false, so a page or UI framework that owns the keyboard keeps it): gives the canvas a tabindex, forwards keys, text (through a hidden textarea) and focus to the wasm, and cancels default actions of keys the page would act on. Without it none of that exists and `web.setTextInput` does nothing.
 * @param {boolean} [o.manualFrames]  No requestAnimationFrame loop: the host calls the wasm's own step export instead (tests, tooling); size changes are not applied, and `wake()` does nothing.
 * The loop is idle-gated when the app's frame returns a `TickResult` (see `web.exportApp`): after an idle answer rAF is re-armed by queued input, a canvas resize or devicePixelRatio change, the wasm's `web.wake()`, or the returned `wake()` (for app-side imports, e.g. a fetch that finished). Any number of wakes before the next frame schedule one.
 * @returns {Promise<{adapter, device, canvas, instance, memory, exports, object(handle:number):object|undefined, wake():void, stop():void}>}  `object` resolves a wasm-side handle (e.g. a `wgz.gpu.Texture.handle`) to its JS WebGPU object, for hosts that fill resources from JS.
 */
export async function start(o) {
	const canvas = o.canvas;
	const con = ['error', 'warn', 'info', 'debug'];
	const log = (level, msg) => {
		console[con[level] || 'log'](`[wgz] ${msg}`);
		if (o.log) o.log(level, msg);
	};
	let runFrame = () => FRAME_IDLE;
	const h = new Host(log);

	let pending = null; // canvas size change waiting for the next frame
	const sched = createFrameScheduler({ raf: (cb) => requestAnimationFrame(cb), caf: (i) => cancelAnimationFrame(i), run: (ms) => runFrame(ms), manual: !!o.manualFrames });
	h.wake = sched.wake;

	const adapter = await h.requestAdapter(o.adapterOptions || {});
	if (!adapter) throw new Error('WebGPU is required but no adapter is available');
	const features = [...(o.requiredFeatures || []), ...(o.optionalFeatures || []).filter((f) => adapter.features.has(f))];
	const device = await h.requestDevice(adapter, { requiredFeatures: features, requiredLimits: o.requiredLimits });
	h.watchDevice(device, null);

	canvas.style.touchAction = 'none';
	const surface = new Surface(canvas);
	const maxDim = device.limits.maxTextureDimension2D;
	const dpr = () => window.devicePixelRatio || 1;
	const measure = () => {
		const r = canvas.getBoundingClientRect();
		return [Math.min(maxDim, Math.max(1, Math.round(r.width * dpr()))), Math.min(maxDim, Math.max(1, Math.round(r.height * dpr())))];
	};
	[canvas.width, canvas.height] = measure();

	// Keyboard (opt-in): the canvas must be focusable, and text arrives through a hidden textarea beside it.
	const keyboard = !!o.keyboard;
	const ownTabindex = keyboard && !canvas.hasAttribute('tabindex');
	const prevOutline = canvas.style.outline;
	let wx = null; // the wasm exports, once instantiated
	let ta = null;
	if (keyboard) {
		if (ownTabindex) { canvas.tabIndex = 0; canvas.style.outline = 'none'; }
		const sendPreedit = !o.preedit ? null : (text, cs, ce) => {
			const [p, n] = h.alloc(text);
			wx.wgz_web_preedit(p, n, cs, ce);
			h.free(p);
			h.wake();
		};
		h.textInput = makeTextInput(canvas, (cp) => { wx.wgz_web_text(cp); h.wake(); }, sendPreedit);
		ta = h.textInput.el;
	}

	const importCtx = makeImportContext();
	const imports = mergeImports(makeImports(h), o.imports, importCtx.ctx);
	const res = o.wasm instanceof Response || (o.wasm && typeof o.wasm.then === 'function') || typeof o.wasm === 'string' || o.wasm instanceof URL
		? (typeof o.wasm === 'string' || o.wasm instanceof URL ? fetch(o.wasm) : Promise.resolve(o.wasm))
		: null;
	let instance;
	if (res) {
		const response = await res;
		try {
			({ instance } = await WebAssembly.instantiateStreaming(response.clone(), { env: imports }));
		} catch (e) {
			({ instance } = await WebAssembly.instantiate(await response.arrayBuffer(), { env: imports }));
		}
	} else {
		({ instance } = await WebAssembly.instantiate(o.wasm, { env: imports }));
	}
	h.bind(instance);
	importCtx.bind(instance);
	const x = instance.exports;
	wx = x;

	const ok = x.wgz_web_start(h.add(adapter), h.add(device), h.add(surface), canvas.width, canvas.height, dpr());
	if (!ok) throw new Error('wgz_web_start reported failure (see log)');

	// Pointer input, forwarded in physical canvas pixels.
	const PHASES = { pointerdown: pointerPhase.down, pointermove: pointerPhase.move, pointerup: pointerPhase.up, pointercancel: pointerPhase.cancel, pointerenter: pointerPhase.enter, pointerleave: pointerPhase.leave };
	const TYPES = { mouse: 0, touch: 1, pen: 2 };
	const onPointer = (e) => {
		const r = canvas.getBoundingClientRect();
		const px = (e.clientX - r.left) * (canvas.width / r.width);
		const py = (e.clientY - r.top) * (canvas.height / r.height);
		if (e.type === 'pointerdown') { try { canvas.setPointerCapture(e.pointerId); } catch (_) { /* synthetic ids */ } }
		x.wgz_web_pointer(PHASES[e.type], e.pointerId, TYPES[e.pointerType] ?? 3, px, py, e.button, e.buttons, e.pressure, e.timeStamp);
		sched.wake();
	};
	for (const t of Object.keys(PHASES)) canvas.addEventListener(t, onPointer);

	let onKey = null, onFocus = null;
	if (keyboard) {
		// Keys: physical position via e.code; modifiers and auto-repeat as the DOM reports them. They keep flowing while the
		// hidden textarea has focus. Keys the page would act on (scroll, tab away, navigate) are cancelled.
		onKey = (e) => {
			const down = e.type === 'keydown';
			if (down && shouldPreventDefault(e, e.currentTarget === ta)) e.preventDefault();
			x.wgz_web_key(keyOrdinal(e.code), down ? 1 : 0, e.repeat ? 1 : 0, packMods(e), e.timeStamp, keyChar(e.key));
			sched.wake();
		};
		for (const el of [canvas, ta]) for (const t of ['keydown', 'keyup']) el.addEventListener(t, onKey);

		// Focus of the canvas+textarea pair, reported once per real change. A click on the canvas while text input is on
		// hands focus on to the textarea so typing keeps working.
		let focused = false;
		const ours = (t) => t === canvas || t === ta;
		onFocus = (e) => {
			const step = focusStep(focused, e.type, ours(e.relatedTarget));
			focused = step.focused;
			if (step.emit) { x.wgz_web_focus(focused ? 1 : 0); sched.wake(); }
			if (e.type === 'focusin' && e.target === canvas && h.textInput.isOn()) ta.focus({ preventScroll: true });
		};
		for (const el of [canvas, ta]) for (const t of ['focusin', 'focusout']) el.addEventListener(t, onFocus);
		if (canvas.ownerDocument.activeElement === canvas) { focused = true; x.wgz_web_focus(1); sched.wake(); }
	}

	// Wheel: see `wheelFromDom` (notches, Win32 sign, and the unit the browser reported). preventDefault needs a
	// non-passive listener, so the page does not scroll while the cursor is over the canvas.
	const onWheel = (e) => {
		e.preventDefault();
		const r = canvas.getBoundingClientRect();
		const px = (e.clientX - r.left) * (canvas.width / r.width);
		const py = (e.clientY - r.top) * (canvas.height / r.height);
		const w = wheelFromDom(e);
		x.wgz_web_wheel(px, py, w.dx, w.dy, e.buttons, e.timeStamp, w.unit);
		sched.wake();
	};
	canvas.addEventListener('wheel', onWheel, { passive: false });
	canvas.style.touchAction = 'none'; // touch drags reach the pointer events instead of scrolling the page

	// Resize: canvas size or devicePixelRatio changes are applied at the start of the next frame.
	const ro = new ResizeObserver((entries) => {
		const e = entries[entries.length - 1];
		const dp = e.devicePixelContentBoxSize && e.devicePixelContentBoxSize[0];
		if (dp) { pending = [dp.inlineSize, dp.blockSize]; sched.wake(); return; }
		const cb = e.contentBoxSize && e.contentBoxSize[0];
		const w = cb ? cb.inlineSize : e.contentRect.width, hh = cb ? cb.blockSize : e.contentRect.height;
		pending = [Math.round(w * dpr()), Math.round(hh * dpr())];
		sched.wake();
	});
	try { ro.observe(canvas, { box: 'device-pixel-content-box' }); } catch (_) { ro.observe(canvas); }
	let mq = null;
	const watchDpr = () => {
		mq = matchMedia(`(resolution: ${dpr()}dppx)`);
		mq.addEventListener('change', () => { pending = measure(); sched.wake(); watchDpr(); }, { once: true });
	};
	watchDpr();

	// Frame loop: the wasm's answer decides whether another frame is scheduled (see createFrameScheduler).
	runFrame = (ms) => {
		if (pending) {
			const w = Math.min(maxDim, Math.max(1, pending[0])), hh = Math.min(maxDim, Math.max(1, pending[1]));
			pending = null;
			if (w !== canvas.width || hh !== canvas.height) {
				canvas.width = w;
				canvas.height = hh;
				x.wgz_web_resize(w, hh, dpr());
			}
		}
		try {
			const answer = x.wgz_web_frame(ms);
			if (o.onFrame) o.onFrame(ms);
			return answer;
		} catch (e) {
			sched.stop();
			log(0, `wasm trapped in frame: ${e && e.message || e}`);
			return FRAME_IDLE;
		}
	};
	sched.start();

	return {
		adapter, device, canvas, instance, memory: instance.exports.memory, exports: x, object: (hnd) => h.get(hnd),
		wake: sched.wake,
		stop() {
			sched.stop(); ro.disconnect();
			for (const t of Object.keys(PHASES)) canvas.removeEventListener(t, onPointer);
			canvas.removeEventListener('wheel', onWheel);
			if (keyboard) for (const el of [canvas, ta]) {
				for (const t of ['keydown', 'keyup']) el.removeEventListener(t, onKey);
				for (const t of ['focusin', 'focusout']) el.removeEventListener(t, onFocus);
			}
			if (h.textInput) h.textInput.destroy();
			if (ownTabindex) { canvas.removeAttribute('tabindex'); canvas.style.outline = prevOutline; }
		},
	};
}
