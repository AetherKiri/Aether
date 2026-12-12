# Aether development

- Preserve the [engine API](abi/include/engine_api.h) and
  [Provider v1](abi/include/engine_runtime_provider.h) ABI.
- Keep engine semantics in runtime providers and UI types in adapters.
  Follow the [native host migration](https://github.com/AetherKiri/Aether/issues/596).

For new engines, opcode semantics or original-engine comparisons, follow
[runtime-development](.agents/skills/runtime-development/SKILL.md).
For individual KiriKiri game fixes, use
[fix-aetherkiri-game-compatibility](.agents/skills/fix-aetherkiri-game-compatibility/SKILL.md).
Skip both workflows for unrelated tasks.
