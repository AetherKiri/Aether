import 'package:flutter/foundation.dart' show listEquals;

enum FrameEnhancementKind { off, preset, custom }

class FrameEnhancementSettings {
  FrameEnhancementSettings({
    required this.kind,
    String? mode,
    List<String>? customChain,
  }) : mode = presetIds.contains(mode) ? mode! : defaultMode,
       customChain =
           customChain != null &&
               customChain.length <= maximumSteps &&
               customChain.every(stageIds.contains)
           ? List.unmodifiable(customChain)
           : defaultChain;

  const FrameEnhancementSettings._off()
    : kind = FrameEnhancementKind.off,
      mode = defaultMode,
      customChain = defaultChain;

  static const off = FrameEnhancementSettings._off();
  static const defaultMode = 'chain_soft';
  static const maximumSteps = 32;
  static const defaultChain = [
    'anime4k_upscale_s',
    'bicubic',
    'anime4k_restore_soft_s',
  ];

  static const presetIds = [
    'chain_4k_max',
    'chain_lossless',
    'chain_ultra',
    'chain_detail',
    'chain_balanced',
    'chain_soft',
    'chain_light',
    'chain_basic',
  ];

  static const stageIds = [
    'anime4k_upscale_s',
    'anime4k_upscale_l',
    'anime4k_upscale_vl',
    'anime4k_restore_s',
    'anime4k_restore_soft_s',
    'anime4k_restore_soft_m',
    'anime4k_restore_l',
    'anime4k_restore_vl',
    'fsr1_easu',
    'fsr1_rcas',
    'bicubic',
    'lanczos',
    'fxaa',
    'ravu_lite_r2',
    'cunny_2x4c',
    'nnedi3_nns16',
  ];

  final FrameEnhancementKind kind;
  final String mode;
  final List<String> customChain;

  static FrameEnhancementSettings? fromJson(Object? value) {
    if (value is! Map) return null;
    final kind = FrameEnhancementKind.values
        .where((kind) => kind.name == value['frame_enhancement_kind'])
        .firstOrNull;
    if (kind == null) return null;
    final mode = value['frame_enhancement_mode'];
    final chain = value['frame_enhancement_custom_chain'];
    return FrameEnhancementSettings(
      kind: kind,
      mode: mode is String ? mode : null,
      customChain: chain is List && chain.every((step) => step is String)
          ? List<String>.from(chain)
          : null,
    );
  }

  Map<String, Object> toJson() => {
    'frame_enhancement_kind': kind.name,
    'frame_enhancement_mode': mode,
    'frame_enhancement_custom_chain': customChain,
  };

  @override
  bool operator ==(Object other) =>
      other is FrameEnhancementSettings &&
      kind == other.kind &&
      mode == other.mode &&
      listEquals(customChain, other.customChain);

  @override
  int get hashCode => Object.hash(kind, mode, Object.hashAll(customChain));
}

class FrameEnhancementCapabilities {
  const FrameEnhancementCapabilities({
    this.presets = const [],
    this.stages = const [],
  });

  final List<String> presets;
  final List<String> stages;

  factory FrameEnhancementCapabilities.fromJson(Map<Object?, Object?>? data) =>
      FrameEnhancementCapabilities(
        presets: _knownIds(
          data?['presets'],
          FrameEnhancementSettings.presetIds,
        ),
        stages: _knownIds(data?['stages'], FrameEnhancementSettings.stageIds),
      );

  static List<String> _knownIds(Object? value, List<String> known) =>
      value is List ? List.unmodifiable(known.where(value.contains)) : const [];
}
