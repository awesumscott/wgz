// A C shim over DXC's IDxcValidator for wgz's dev steps (docs/design/d3d12-backend.md, "Shaders"; `dxc.zig` wraps it). It
// loads the validator library of the pinned DXC Linux package (`lib/libdxil.so`) with dlopen, so nothing links against it,
// and only the test module of `dxil_val_tests.zig` is built with it: the wgz module never links C++.

#include "dxcapi.h"

#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

namespace {

DxcCreateInstanceProc create_instance = nullptr;

// The container handed to the validator: a read-only view of the caller's bytes.
struct View final : public IDxcBlob {
  const void *data;
  size_t size;
  ULONG refs = 1;

  View(const void *d, size_t s) : data(d), size(s) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
    if (iid == __uuidof(IUnknown) || iid == __uuidof(IDxcBlob)) {
      AddRef();
      *out = this;
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
  ULONG STDMETHODCALLTYPE Release() override {
    ULONG left = --refs;
    if (left == 0) delete this;
    return left;
  }
  LPVOID STDMETHODCALLTYPE GetBufferPointer() override { return const_cast<void *>(data); }
  SIZE_T STDMETHODCALLTYPE GetBufferSize() override { return size; }
};

char *copy(const void *bytes, size_t len) {
  char *out = static_cast<char *>(malloc(len + 1));
  if (out == nullptr) return nullptr;
  memcpy(out, bytes, len);
  out[len] = 0;
  return out;
}

} // namespace

extern "C" {

// Loads the validator library at `path`. 0 on success; otherwise -1 and dlerror's message in `*err` (free with
// wgz_dxc_free).
int wgz_dxc_open(const char *path, char **err) {
  *err = nullptr;
  void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (lib == nullptr) {
    const char *msg = dlerror();
    *err = copy(msg, strlen(msg));
    return -1;
  }
  create_instance = reinterpret_cast<DxcCreateInstanceProc>(dlsym(lib, "DxcCreateInstance"));
  if (create_instance == nullptr) {
    const char *msg = "no DxcCreateInstance";
    *err = copy(msg, strlen(msg));
    return -1;
  }
  return 0;
}

// Validates the container `data` with `flags` (DxcValidatorFlags). Returns the HRESULT of the call itself. On success
// `*status` is the validation's HRESULT (0: valid), `digest` the digest of the copy the validator hashed (zeros when it
// returned none), and `*text` its messages (free with wgz_dxc_free; null when there are none).
int wgz_dxc_validate(const void *data, size_t size, uint32_t flags, int32_t *status, uint8_t digest[16], char **text,
                     size_t *text_len) {
  *text = nullptr;
  *text_len = 0;
  memset(digest, 0, 16);
  IDxcValidator *validator = nullptr;
  HRESULT hr = create_instance(CLSID_DxcValidator, __uuidof(IDxcValidator), reinterpret_cast<void **>(&validator));
  if (FAILED(hr)) return hr;
  View *view = new View(data, size);
  IDxcOperationResult *result = nullptr;
  hr = validator->Validate(view, flags, &result);
  view->Release();
  validator->Release();
  if (FAILED(hr)) return hr;
  HRESULT verdict = S_OK;
  result->GetStatus(&verdict);
  *status = verdict;
  IDxcBlob *hashed = nullptr;
  if (SUCCEEDED(result->GetResult(&hashed)) && hashed != nullptr) {
    if (hashed->GetBufferSize() >= 20) memcpy(digest, static_cast<const uint8_t *>(hashed->GetBufferPointer()) + 4, 16);
    hashed->Release();
  }
  IDxcBlobEncoding *errors = nullptr;
  if (SUCCEEDED(result->GetErrorBuffer(&errors)) && errors != nullptr) {
    if (errors->GetBufferSize() != 0) {
      *text_len = errors->GetBufferSize();
      *text = copy(errors->GetBufferPointer(), *text_len);
    }
    errors->Release();
  }
  result->Release();
  return S_OK;
}

void wgz_dxc_free(void *p) { free(p); }

// Checks the COM contract of the view handed to the validator, which this validator release never queries: IUnknown and
// IDxcBlob answer with the view and a reference, any other interface with E_NOINTERFACE and null. 1 when it holds.
int wgz_dxc_view_check(void) {
  static const char bytes[4] = {'D', 'X', 'B', 'C'};
  View *view = new View(bytes, sizeof bytes);
  void *unknown = nullptr, *blob = nullptr, *other = reinterpret_cast<void *>(1);
  bool ok = view->QueryInterface(__uuidof(IUnknown), &unknown) == S_OK && unknown == view;
  ok = ok && view->QueryInterface(__uuidof(IDxcBlob), &blob) == S_OK && blob == view;
  ok = ok && view->QueryInterface(__uuidof(IDxcValidator), &other) == E_NOINTERFACE && other == nullptr;
  ok = ok && view->GetBufferSize() == sizeof bytes && view->Release() == 2 && view->Release() == 1;
  view->Release();
  return ok ? 1 : 0;
}

} // extern "C"
