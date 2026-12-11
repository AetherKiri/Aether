import 'package:flutter/material.dart';

import 'astryx.dart';
import 'shell_model.dart';

Widget gameGraphicsSettings(
  BuildContext context,
  GamePlaybackOverrides value,
  ValueChanged<GamePlaybackOverrides> onChanged,
) => _setting(
  context,
  label: tr(context, 'Scaling filter', '画面缩放滤镜'),
  key: const Key('game-scaling-filter'),
  value: value.scaling?.name ?? '',
  options: [
    ('', tr(context, 'Use app settings', '跟随应用设置')),
    (GameScaling.linear.name, tr(context, 'Linear', '线性')),
    (GameScaling.nearest.name, tr(context, 'Nearest', '最近邻')),
  ],
  onChanged: (filter) => onChanged((
    scaling: GameScaling.values
        .where((value) => value.name == filter)
        .firstOrNull,
    touchControls: value.touchControls,
    keyboardOpacity: value.keyboardOpacity,
    controlLayout: value.controlLayout,
  )),
);

Widget gameControlSettings(
  BuildContext context,
  PlaybackPreferences app,
  GamePlaybackOverrides value,
  ValueChanged<GamePlaybackOverrides> onChanged,
) {
  final effective = value.resolve(app);
  final opacity = '${(effective.keyboardOpacity * 100).round()}%';
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      _setting(
        context,
        label: tr(context, 'Game controls button', '游戏按键入口'),
        key: const Key('game-touch-controls'),
        value: switch (value.touchControls) {
          true => 'show',
          false => 'hide',
          null => '',
        },
        options: [
          ('', tr(context, 'Use app settings', '跟随应用设置')),
          ('show', tr(context, 'Show', '显示')),
          ('hide', tr(context, 'Hide', '隐藏')),
        ],
        onChanged: (mode) => onChanged((
          scaling: value.scaling,
          touchControls: switch (mode) {
            'show' => true,
            'hide' => false,
            _ => null,
          },
          keyboardOpacity: value.keyboardOpacity,
          controlLayout: value.controlLayout,
        )),
      ),
      if (effective.touchControls) ...[
        _setting(
          context,
          label: tr(context, 'On-screen key layout', '虚拟按键布局'),
          key: const Key('game-control-layout'),
          value: (value.controlLayout ?? GameControlLayout.standard).name,
          options: [
            (GameControlLayout.standard.name, tr(context, 'Standard', '标准')),
            (
              GameControlLayout.directions.name,
              tr(context, 'Directions', '方向键'),
            ),
            (GameControlLayout.actions.name, tr(context, 'Action keys', '操作键')),
          ],
          onChanged: (layout) {
            final selected = GameControlLayout.values.byName(layout);
            onChanged((
              scaling: value.scaling,
              touchControls: value.touchControls,
              keyboardOpacity: value.keyboardOpacity,
              controlLayout: selected == GameControlLayout.standard
                  ? null
                  : selected,
            ));
          },
        ),
        Text(
          tr(context, 'Virtual keyboard opacity', '虚拟键盘不透明度'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Slider(
          key: const Key('game-keyboard-opacity'),
          min: 0.2,
          max: 1,
          divisions: 16,
          value: effective.keyboardOpacity,
          label: opacity,
          semanticFormatterCallback: (amount) => '${(amount * 100).round()}%',
          onChanged: (amount) => onChanged((
            scaling: value.scaling,
            touchControls: value.touchControls,
            keyboardOpacity: amount,
            controlLayout: value.controlLayout,
          )),
        ),
        if (value.keyboardOpacity != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => onChanged((
                scaling: value.scaling,
                touchControls: value.touchControls,
                keyboardOpacity: null,
                controlLayout: value.controlLayout,
              )),
              child: Text(tr(context, 'Use app opacity', '恢复应用的不透明度')),
            ),
          ),
      ],
    ],
  );
}

Widget _setting(
  BuildContext context, {
  required String label,
  required Key key,
  required String value,
  required List<(String, String)> options,
  required ValueChanged<String> onChanged,
}) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Text(label, style: Theme.of(context).textTheme.titleMedium),
    Semantics(
      label: label,
      child: DropdownButton<String>(
        key: key,
        isExpanded: true,
        value: value,
        items: [
          for (final (id, name) in options)
            DropdownMenuItem(value: id, child: Text(name)),
        ],
        onChanged: (option) {
          if (option != null) onChanged(option);
        },
      ),
    ),
  ],
);
