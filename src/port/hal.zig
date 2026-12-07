//! What the port's core and its backends share (`docs/design/d3d12-backend.md`, "Core and backends"). The backend objects join it
//! with the interface slices; for now it is the error set every backend call maps its failures into.

/// Every way a backend call the port makes can fail: Vulkan's `VkResult` errors (`vk.check`), and D3D12's `HRESULT`s mapped into
/// the same names. `PoolFull` is a descriptor pool or heap with no room left for a request.
pub const Error = error{ OutOfHostMemory, OutOfDeviceMemory, DeviceLost, SurfaceLost, OutOfDate, Timeout, NotReady, PoolFull, Unknown };
