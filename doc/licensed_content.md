# Licensed Content Handlers

[简体中文](licensed_content.zh-CN.md)

Some runtimes recognize resources whose reader or codec is best supplied
outside the shared engine. AetherKiri exposes a process-local host service for
those format integrations.

This service is an integration boundary, not a DRM or license check. The host
module that installs it is responsible for verifying its own authorization and
for keeping its callbacks valid while engine handles need them. AetherKiri
includes built-in EAGLS native-save and C,system Tink/Song handlers and installs
both through this service. A separately licensed module can still replace the
table for future handles.

## Contract

The public types are in `abi/include/engine_runtime_provider.h`; the installer
is declared in `abi/include/engine_api.h`.

```c++
engine_runtime_licensed_content_host_v1_t handler{};
handler.struct_size = sizeof(handler);
handler.api_version = ENGINE_RUNTIME_LICENSED_CONTENT_HOST_API_VERSION;
handler.user_data = &myLicensedHandler;
handler.transform = &myTransform;
handler.release = &myRelease;

engine_install_licensed_content_host(&handler);
```

Install the table before calling `engine_create`. A successful call copies
the table, so the caller may reuse the table immediately. Replacing the
table or passing null to unregister it affects future handles only. Invalid
replacements leave the current table active. The host must keep the callbacks
and `user_data` alive while registered and until all handles using them
have been destroyed.

The standard internal runtime build installs a combined table for
`EAGLS_FULL_CG_SAVE` and `TINK_AUDIO` before engine handles are created. This
is an ordinary table: installing another one after runtime registration
replaces it for future handles, including EAGLS and C,system. A replacement
that needs both built-in kinds must handle both itself. Passing null
unregisters the built-in table for future handles.

`transform` receives the runtime id, the content kind, an immutable input
buffer and caller-owned error storage. It returns a newly allocated output
buffer and size. The runtime copies the result and then calls `release` with
the same buffer and size. Callbacks may run on a runtime worker thread, so
they must be thread-safe and must not call back into the engine.

| Kind | Input | Output |
| --- | --- | --- |
| `ENGINE_RUNTIME_LICENSED_CONTENT_EAGLS_FULL_CG_SAVE` | Original EAGLS `GlobalSave.sav` bytes found in the save bank. | UTF-8 JSON matching Aether's `aether-eagls-global.json` profile: `version`, `frame_ms`, `numbers`, `strings`, and optional `seen` / `gallery_flags`. |
| `ENGINE_RUNTIME_LICENSED_CONTENT_TINK_AUDIO` | Raw indexed Tink/Song payload. A 12-byte container prefix may precede either signature. | Complete RIFF/WAVE or Ogg audio stream. |

Return `ENGINE_RESULT_NOT_SUPPORTED` when the module does not handle a request.
Other non-success results are treated as rejection. `transform` must set
`out_output` and `out_output_size` only for `ENGINE_RESULT_OK`.
