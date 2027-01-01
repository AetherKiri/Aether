# 授权内容处理接口

[English](licensed_content.md)

部分运行时能识别的资源更适合由共享引擎之外的模块提供读取器或解码器。
AetherKiri 为这类格式接入提供一个进程内主机服务。

这不是 DRM 或授权校验。安装该服务的模块需要自行确认授权，并保证回调在
使用中的引擎句柄生命周期内保持有效。AetherKiri 内置 EAGLS 原生档读取器和
C,system Tink/Song 音频解码器，并通过该服务安装二者。单独授权的模块仍可为
之后创建的句柄替换这份处理表。

## 接口约定

公共类型位于 `abi/include/engine_runtime_provider.h`，安装函数声明在
`abi/include/engine_api.h`。

```c++
engine_runtime_licensed_content_host_v1_t handler{};
handler.struct_size = sizeof(handler);
handler.api_version = ENGINE_RUNTIME_LICENSED_CONTENT_HOST_API_VERSION;
handler.user_data = &myLicensedHandler;
handler.transform = &myTransform;
handler.release = &myRelease;

engine_install_licensed_content_host(&handler);
```

请在会话执行 `engine_create` 之前安装。安装成功时引擎已复制处理表，调用方
可以立即复用该表。更换处理表或传入空指针注销服务只影响之后创建的句柄。
替换失败时保留前一份处理表。宿主必须保证回调和 `user_data` 在注册期间以及
所有使用这份处理表的句柄销毁前持续有效。

标准内部运行时构建会在创建引擎句柄前安装一份同时处理
`EAGLS_FULL_CG_SAVE` 和 `TINK_AUDIO` 的处理表。它仍是普通处理表：在运行时
注册之后再安装新表，会替换之后创建的句柄所用的处理表，EAGLS 和 C,system
也包含在内。同时需要这两种内置能力的替换模块必须自行处理两种类型。传入
空指针会为之后创建的句柄注销内置处理表。

`transform` 接收运行时 id、内容类型、不可变输入缓冲和错误缓冲，返回新分配
的输出缓冲及长度。运行时会复制结果，再用相同缓冲和长度调用 `release`。
回调可能在运行时工作线程上执行，因此必须线程安全，且不得回调引擎。

| 类型 | 输入 | 输出 |
| --- | --- | --- |
| `ENGINE_RUNTIME_LICENSED_CONTENT_EAGLS_FULL_CG_SAVE` | 从存档目录读到的原始 EAGLS `GlobalSave.sav` 字节。 | 与 Aether `aether-eagls-global.json` 相同结构的 UTF-8 JSON：`version`、`frame_ms`、`numbers`、`strings`，可选 `seen` / `gallery_flags`。 |
| `ENGINE_RUNTIME_LICENSED_CONTENT_TINK_AUDIO` | 索引中的原始 Tink/Song 载荷；任一签名之前都可能带 12 字节容器前缀。 | 完整的 RIFF/WAVE 或 Ogg 音频流。 |

模块不处理请求时返回 `ENGINE_RESULT_NOT_SUPPORTED`，其他非成功结果按拒绝
处理。只有 `ENGINE_RESULT_OK` 才允许设置 `out_output` 与
`out_output_size`。
