import 'package:flutter/material.dart';

import 'astryx.dart';
import 'shell_model.dart';

const _presetLabels = {
  'chain_4k_max': ('4K Ultimate (Extreme Load)', '4K 极致（极高负载）'),
  'chain_lossless': ('Lossless Detail (Extreme Load)', '无损画质（极高负载）'),
  'chain_ultra': ('Ultra-Clear Balance (High Load)', '超清平衡（高负载）'),
  'chain_detail': ('High Definition (Medium-High Load)', '高精细（中高负载）'),
  'chain_balanced': ('Balanced Enhancement (Medium Load)', '均衡增强（中等负载）'),
  'chain_soft': (
    'Soft Clarity (Recommended, Medium-Low Load)',
    '柔和清晰（推荐，中低负载）',
  ),
  'chain_light': ('Light Enhancement (Low Load)', '轻量增强（低负载）'),
  'chain_basic': ('Basic Enhancement (Lowest Load)', '基础增强（最低负载）'),
};

const _algorithmLabels = {
  'anime4k_upscale_s': 'Anime4K Upscale S',
  'anime4k_upscale_l': 'Anime4K Upscale L',
  'anime4k_upscale_vl': 'Anime4K Upscale VL',
  'anime4k_restore_s': 'Anime4K Restore S',
  'anime4k_restore_soft_s': 'Anime4K Restore Soft S',
  'anime4k_restore_soft_m': 'Anime4K Restore Soft M',
  'anime4k_restore_l': 'Anime4K Restore L',
  'anime4k_restore_vl': 'Anime4K Restore VL',
  'fsr1_easu': 'FSR1 EASU',
  'fsr1_rcas': 'FSR1 RCAS',
  'lanczos': 'Lanczos',
  'fxaa': 'FXAA',
  'ravu_lite_r2': 'RAVU-Lite R2',
  'cunny_2x4c': 'CuNNy 2x4C',
  'nnedi3_nns16': 'NNEDI3 nns16',
};

String _presetLabel(BuildContext context, String id) {
  final labels = _presetLabels[id];
  return labels == null ? id : tr(context, labels.$1, labels.$2);
}

String _algorithmLabel(BuildContext context, String id) => id == 'bicubic'
    ? tr(context, 'Bicubic', '双三次')
    : _algorithmLabels[id] ?? id;

String _kindLabel(BuildContext context, FrameEnhancementKind kind) =>
    switch (kind) {
      FrameEnhancementKind.off => tr(context, 'Off', '关闭'),
      FrameEnhancementKind.preset => tr(context, 'Preset', '预设'),
      FrameEnhancementKind.custom => tr(context, 'Custom', '自定义'),
    };

String _selectionLabel(BuildContext context, FrameEnhancementSettings value) =>
    switch (value.kind) {
      FrameEnhancementKind.off => _kindLabel(context, value.kind),
      FrameEnhancementKind.preset => _presetLabel(context, value.mode),
      FrameEnhancementKind.custom => tr(
        context,
        'Custom (${value.customChain.length} steps)',
        '自定义（${value.customChain.length} 个步骤）',
      ),
    };

bool showsFrameEnhancement(
  FrameEnhancementCapabilities capabilities,
  FrameEnhancementSettings? value, {
  FrameEnhancementSettings? gameFile,
}) =>
    capabilities.presets.isNotEmpty ||
    capabilities.stages.isNotEmpty ||
    value != null && value.kind != FrameEnhancementKind.off ||
    gameFile != null;

class GameFrameEnhancementEditor extends StatelessWidget {
  const GameFrameEnhancementEditor({
    super.key,
    required this.keyPrefix,
    required this.value,
    required this.capabilities,
    required this.onChanged,
    this.inherited,
    this.inheritsGameFile = false,
  });

  final String keyPrefix;
  final FrameEnhancementSettings? value;
  final FrameEnhancementCapabilities capabilities;
  final ValueChanged<FrameEnhancementSettings?>? onChanged;
  final FrameEnhancementSettings? inherited;
  final bool inheritsGameFile;

  void _select(FrameEnhancementSettings? selection) {
    if (selection != value) onChanged?.call(selection);
  }

  bool _available(FrameEnhancementSettings selection) =>
      switch (selection.kind) {
        FrameEnhancementKind.off => true,
        FrameEnhancementKind.preset => capabilities.presets.contains(
          selection.mode,
        ),
        FrameEnhancementKind.custom =>
          capabilities.stages.isNotEmpty &&
              selection.customChain.every(capabilities.stages.contains),
      };

  @override
  Widget build(BuildContext context) {
    final selection = value;
    final base = selection ?? inherited ?? FrameEnhancementSettings.off;
    final presets = FrameEnhancementSettings.presetIds
        .where(capabilities.presets.contains)
        .toList();
    final stages = FrameEnhancementSettings.stageIds
        .where(capabilities.stages.contains)
        .toList();
    final offeredKinds = {
      FrameEnhancementKind.off: true,
      FrameEnhancementKind.preset: presets.isNotEmpty,
      FrameEnhancementKind.custom: stages.isNotEmpty,
    };
    final effective = selection ?? inherited;
    final unavailable = effective != null && !_available(effective);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        _choice(
          name: 'kind',
          label: tr(context, 'Frame enhancement', '画面增强'),
          selected: selection?.kind.name ?? '',
          options: [
            if (inherited != null) ('', tr(context, 'Inherit', '跟随设置'), true),
            for (final MapEntry(key: kind, value: canSelect)
                in offeredKinds.entries)
              if (canSelect || kind == selection?.kind)
                (kind.name, _kindLabel(context, kind), canSelect),
          ],
          onSelected: (kind) {
            if (kind.isEmpty) {
              _select(null);
              return;
            }
            final selectedKind = FrameEnhancementKind.values.byName(kind);
            final mode =
                selectedKind == FrameEnhancementKind.preset &&
                    presets.isNotEmpty &&
                    !presets.contains(base.mode)
                ? (presets.contains(FrameEnhancementSettings.defaultMode)
                      ? FrameEnhancementSettings.defaultMode
                      : presets.first)
                : base.mode;
            _select(
              FrameEnhancementSettings(
                kind: selectedKind,
                mode: mode,
                customChain: base.customChain,
              ),
            );
          },
        ),
        if (selection == null && inherited != null)
          Text(
            inheritsGameFile
                ? tr(
                    context,
                    'Game file · ${_selectionLabel(context, base)}',
                    '游戏文件 · ${_selectionLabel(context, base)}',
                  )
                : tr(
                    context,
                    'App settings · ${_selectionLabel(context, base)}',
                    '应用设置 · ${_selectionLabel(context, base)}',
                  ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (unavailable)
          Text(
            tr(context, 'Selected enhancement unavailable', '所选画面增强不可用'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (selection?.kind == FrameEnhancementKind.preset)
          _choice(
            name: 'preset',
            label: tr(context, 'Enhancement effect', '增强效果'),
            selected: base.mode,
            options: [
              for (final id in presets) (id, _presetLabel(context, id), true),
              if (!presets.contains(base.mode))
                (base.mode, _presetLabel(context, base.mode), false),
            ],
            onSelected: (mode) => _select(
              FrameEnhancementSettings(
                kind: base.kind,
                mode: mode,
                customChain: base.customChain,
              ),
            ),
          ),
        if (selection?.kind == FrameEnhancementKind.custom)
          ..._customChain(context, base, stages),
      ],
    );
  }

  List<Widget> _customChain(
    BuildContext context,
    FrameEnhancementSettings selection,
    List<String> stages,
  ) {
    final chain = selection.customChain;
    void update(List<String> next) => _select(
      FrameEnhancementSettings(
        kind: selection.kind,
        mode: selection.mode,
        customChain: next,
      ),
    );
    VoidCallback? move(int index, int offset) {
      final destination = index + offset;
      if (onChanged == null || destination < 0 || destination >= chain.length) {
        return null;
      }
      return () {
        final next = chain.toList();
        next.insert(destination, next.removeAt(index));
        update(next);
      };
    }

    return [
      if (chain.isEmpty) Text(tr(context, 'No algorithms added.', '尚未添加算法。')),
      for (var index = 0; index < chain.length; index++) ...[
        Row(
          children: [
            Expanded(
              child: Text(tr(context, 'Step ${index + 1}', '步骤 ${index + 1}')),
            ),
            IconButton(
              key: Key('$keyPrefix-up-$index'),
              tooltip: tr(
                context,
                'Move step ${index + 1} up',
                '上移步骤 ${index + 1}',
              ),
              icon: const Icon(Icons.arrow_upward),
              onPressed: move(index, -1),
            ),
            IconButton(
              key: Key('$keyPrefix-down-$index'),
              tooltip: tr(
                context,
                'Move step ${index + 1} down',
                '下移步骤 ${index + 1}',
              ),
              icon: const Icon(Icons.arrow_downward),
              onPressed: move(index, 1),
            ),
            IconButton(
              key: Key('$keyPrefix-remove-$index'),
              tooltip: tr(
                context,
                'Remove step ${index + 1}',
                '移除步骤 ${index + 1}',
              ),
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: onChanged == null
                  ? null
                  : () => update(chain.toList()..removeAt(index)),
            ),
          ],
        ),
        _choice(
          name: 'step-$index',
          label: tr(
            context,
            'Step ${index + 1} algorithm',
            '步骤 ${index + 1} 算法',
          ),
          selected: chain[index],
          options: [
            for (final id in stages) (id, _algorithmLabel(context, id), true),
            if (!stages.contains(chain[index]))
              (chain[index], _algorithmLabel(context, chain[index]), false),
          ],
          onSelected: (id) => update(chain.toList()..[index] = id),
        ),
      ],
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          key: Key('$keyPrefix-add'),
          onPressed:
              onChanged == null ||
                  stages.isEmpty ||
                  chain.length >= FrameEnhancementSettings.maximumSteps
              ? null
              : () => update([...chain, stages.first]),
          icon: const Icon(Icons.add),
          label: Text(tr(context, 'Add step', '添加步骤')),
        ),
      ),
    ];
  }

  Widget _choice({
    required String name,
    required String label,
    required String selected,
    required List<(String, String, bool)> options,
    required ValueChanged<String> onSelected,
  }) => Semantics(
    label: label,
    child: DropdownButton<String>(
      key: Key('$keyPrefix-$name'),
      isExpanded: true,
      value: selected,
      items: [
        for (final (id, title, enabled) in options)
          DropdownMenuItem(
            value: id,
            enabled: enabled,
            child: Text(title, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged:
          onChanged == null ||
              !options.any((option) => option.$3 && option.$1 != selected)
          ? null
          : (choice) {
              if (choice != null && choice != selected) onSelected(choice);
            },
    ),
  );
}
