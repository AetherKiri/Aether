import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

typedef _Fields = Map<String, Object?>;

_Fields _object(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : const {};

Iterable<_Fields> _rows(Object? value) sync* {
  if (value is! List) return;
  for (final row in value) {
    if (row is Map) yield _object(row);
  }
}

class XSystemModifierDialog extends StatefulWidget {
  const XSystemModifierDialog({
    super.key,
    required this.session,
    required this.runtime,
  });

  final int session;
  final String runtime;

  @override
  State<XSystemModifierDialog> createState() => _XSystemModifierDialogState();
}

class _XSystemModifierDialogState extends State<XSystemModifierDialog> {
  static const _asset = 'assets/xsystem_modifiers.json';

  _Fields _schema = const {};
  _Fields? _state;
  _Fields _profile = const {};
  Timer? _timer;
  bool _started = false;
  bool _stopped = false;
  bool _opening = false;
  bool _reading = false;
  String? _failure;
  bool? _lastActionAccepted;
  Future<void> _writes = Future.value();
  int _pendingWrites = 0;
  int _writeRevision = 0;
  int _lockRevision = 0;
  int? _pendingLocks;

  String get _profileId => _profile['id'] as String? ?? '';
  int get _locks => _pendingLocks ?? _state?['locks'] as int? ?? 0;
  bool _allowed(String requirement) =>
      requirement.isEmpty || _state?[requirement] == true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_open(DefaultAssetBundle.of(context)));
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    if (_stopped) return;
    _stopped = true;
    _timer?.cancel();
    // Stop at pop, before a newly opened panel on the same session can report.
    if (_opening) unawaited(_request('close'));
  }

  Future<_Fields?> _request(
    String operation, {
    String? payload,
    String? profile,
  }) async {
    try {
      return await runtimeChannel
          .invokeMapMethod<String, Object?>('xsystemModifier', {
            'session': widget.session,
            'operation': operation,
            'payload': ?payload,
            'profile': ?profile,
          });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> _open(AssetBundle assets) async {
    try {
      _schema = _object(jsonDecode(await assets.loadString(_asset)));
    } on Object {
      if (mounted) setState(() => _failure = 'profile');
      return;
    }
    if (!mounted || _stopped) return;
    _opening = true;
    final reply = await _request('open');
    if (!mounted || _stopped) return;
    if (reply?['ok'] != true) {
      setState(() => _failure = 'unsupported');
      return;
    }
    _readState(reply?['state']);
    _timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(_poll()),
    );
  }

  void _readState(Object? value) {
    if (value is! Map) return;
    final state = _object(value);
    final profile = _rows(_schema['games'])
        .where(
          (candidate) =>
              candidate['engine'] == widget.runtime &&
              candidate['id'] == state['game'],
        )
        .firstOrNull;
    setState(() {
      if (profile?['id'] != _profile['id']) {
        _pendingLocks = null;
        _lastActionAccepted = null;
      }
      _state = state;
      _profile = profile ?? const {};
      _failure = null;
    });
  }

  Future<void> _poll() async {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (_stopped ||
        _reading ||
        _pendingWrites > 0 ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    _reading = true;
    final revision = _writeRevision;
    try {
      final reply = await _request('read');
      if (!mounted || _stopped || revision != _writeRevision) return;
      if (reply?['ok'] == true) {
        _readState(reply?['state']);
      } else {
        setState(() => _failure = 'read');
      }
    } finally {
      _reading = false;
    }
  }

  Future<bool> _submit(Future<bool> Function(String) work) {
    final profile = _profileId;
    _writeRevision++;
    _pendingWrites++;
    final queued = _writes.then((_) async {
      try {
        if (!mounted || _stopped || _profileId != profile) return false;
        final accepted = await work(profile);
        if (mounted && !_stopped) {
          setState(() => _lastActionAccepted = accepted);
        }
        return accepted;
      } finally {
        _pendingWrites--;
        if (mounted && _pendingWrites == 0) unawaited(_poll());
      }
    });
    _writes = queued.then<void>((_) {});
    return queued;
  }

  Future<bool> _writeLocks(int mask, String profile) async =>
      (await _request(
        'locks',
        payload: mask.toString(),
        profile: profile,
      ))?['ok'] ==
      true;

  Future<bool> _sendAction(Object action) async =>
      (await _request(
        'action',
        payload: action is String ? action : jsonEncode(action),
      ))?['ok'] ==
      true;

  Future<bool> _send(Object action) async {
    if (_profileId == 'rance10' &&
        action is Map &&
        action['perFindTreasure'] == 999) {
      return _changeLocks(_locks | (1 << 10), action: action);
    }
    return _submit((_) => _sendAction(action));
  }

  Future<bool> _changeLocks(int mask, {Object? action}) {
    final revision = ++_lockRevision;
    setState(() => _pendingLocks = mask);
    return _submit((profile) async {
      final accepted = await _writeLocks(mask, profile);
      final actionAccepted =
          action == null || (mounted && !_stopped && await _sendAction(action));
      if (mounted && !_stopped) {
        setState(() {
          if (accepted && _profileId == profile && _state != null) {
            _state = {..._state!, 'locks': mask};
          }
          if (revision == _lockRevision) _pendingLocks = null;
        });
      }
      return accepted && actionAccepted;
    });
  }

  Future<bool> _streamer(bool enabled) => _changeLocks(
    enabled ? _locks & ~(1 << 11) : _locks | (1 << 11),
    action: {
      'streamerMode': enabled ? 1 : 0,
      if (!enabled) 'streamerPopup': true,
    },
  );

  Future<bool> _code(String value) => switch (value) {
    '开启主播模式' => _streamer(true),
    '关闭主播模式' || '灌注Eins陈谢谢喵' || '关注Eins陈谢谢喵' => _streamer(false),
    _ => _send({'cheatCode': value}),
  };

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(title, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _actions(Iterable<_Fields> actions, String requirement) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final row in actions)
        if (row['action'] case final action?)
          FilledButton.tonal(
            onPressed:
                _allowed(switch (action) {
                  {'r01UnlockGallery': _} || {'r02UnlockGallery': _} => '',
                  {'srResetAllActions': _} => 'inGame',
                  _ => requirement,
                })
                ? () => _send(action)
                : null,
            child: Text(row['label'] as String),
          ),
    ],
  );

  Widget _values(
    String title,
    String id,
    Object? fields,
    String requirement, [
    _Fields? quickAction,
  ]) => ExpansionTile(
    key: ValueKey((_profileId, id)),
    title: Text(title),
    enabled: _allowed(requirement),
    maintainState: true,
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _ModifierValues(
        fields: _rows(fields).toList(),
        values: _state ?? const {},
        enabled: _allowed(requirement),
        submit: _send,
      ),
      if (quickAction != null && quickAction.isNotEmpty)
        _actions([quickAction], requirement),
    ],
  );

  Iterable<Widget> _content() sync* {
    final failure = _failure;
    if (failure != null) {
      yield Text(switch (failure) {
        'profile' => tr(
          context,
          'Could not load modifier profiles.',
          '无法读取修改器配置。',
        ),
        'unsupported' => tr(
          context,
          'The modifier is unavailable for this session.',
          '当前会话无法使用修改器。',
        ),
        _ => tr(
          context,
          'Could not read game state. Retrying…',
          '无法读取游戏状态，正在重试…',
        ),
      });
    }
    if (_state == null) {
      if (failure == null) {
        yield Text(tr(context, 'Reading game state…', '正在读取游戏状态…'));
        yield const LinearProgressIndicator();
      }
      return;
    }
    if (_profile.isEmpty) {
      yield Text(
        tr(context, 'This game has no modifier profile.', '当前游戏暂不支持修改器。'),
      );
      return;
    }
    yield Text(
      _allowed('inGame')
          ? tr(
              context,
              'Live locks keep the selected values in game.',
              '实时锁定会在游戏中保持所选数值。',
            )
          : tr(
              context,
              'Enter the game to enable the available actions.',
              '请先进入游戏，相关操作会自动解锁。',
            ),
    );
    if (_profileId == 'rance10') {
      yield SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr(context, 'Streamer mode', '主播模式')),
        value: _allowed('streamerMode'),
        onChanged: _allowed('streamerModeSupported') ? _streamer : null,
      );
    }

    final lockRows = _rows(_profile['locks']).toList();
    if (lockRows.isNotEmpty) {
      yield _heading(tr(context, 'Live locks', '实时锁定'));
      for (final row in lockRows) {
        final bit = row['bit'] as int;
        yield SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(row['label'] as String),
          value: _locks & bit != 0,
          onChanged: (on) => _changeLocks(on ? _locks | bit : _locks & ~bit),
        );
      }
      final bits = lockRows.fold(0, (mask, row) => mask | (row['bit'] as int));
      yield Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton(
          onPressed: _locks & bits == 0
              ? null
              : () => _changeLocks(_locks & ~bits),
          child: Text(tr(context, 'Turn off all locks', '关闭所有锁定')),
        ),
      );
    }
    for (final (key, title, requirement) in [
      ('actions', tr(context, 'Quick actions', '快捷操作'), 'inGame'),
      ('battle_actions', tr(context, 'Battle', '战斗'), 'inBattle'),
    ]) {
      final rows = _rows(_profile[key]);
      if (rows.isNotEmpty) {
        yield _heading(title);
        yield _actions(rows, requirement);
      }
    }
    final resources = _profile['resources'];
    if (_rows(resources).isNotEmpty) {
      yield _values(
        _profile['resource_title'] as String? ??
            tr(context, 'Resources', '资源修改'),
        'resources',
        resources,
        'inGame',
        _object(_profile['resource_action']),
      );
    }
    for (final (index, panel) in _rows(_profile['panels']).indexed) {
      yield _values(
        panel['label'] as String,
        'panel-$index',
        panel['fields'],
        panel['battle'] == true ? 'inBattle' : 'inGame',
      );
    }
    if (_profile['characters'] case final Map characters) {
      yield _heading(tr(context, 'Character attributes', '角色属性'));
      yield _ModifierCharacters(
        key: ValueKey(_profileId),
        schema: _object(characters),
        state: _state!,
        enabled: _allowed('inGame'),
        submit: _send,
      );
    }
    final readouts = _rows(_profile['readonly']);
    if (readouts.isNotEmpty) {
      yield _heading(tr(context, 'Live values', '实时数值'));
      for (final row in readouts) {
        yield ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(row['label'] as String),
          trailing: Text(_state?[row['key']]?.toString() ?? '—'),
        );
      }
    }
    if (_profile['codes'] == true) {
      yield _heading(tr(context, 'Cheat codes', '作弊码'));
      yield _ModifierCodes(
        presets: _rows(_schema['codes']).toList(),
        submit: _code,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = tr(context, 'Modifier', '修改器');
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _stop();
      },
      child: Dialog(
        child: SizedBox(
          width: 560,
          height: math.min(640, MediaQuery.sizeOf(context).height * .82),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _profile.isEmpty
                            ? title
                            : '$title · ${_profile['name']}',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(tr(context, 'Done', '完成')),
                    ),
                  ],
                ),
                const Divider(),
                if (_lastActionAccepted case final accepted?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      accepted
                          ? tr(context, 'Action submitted.', '操作已提交。')
                          : tr(
                              context,
                              'Action failed. Check the game state and try again.',
                              '操作未成功，请确认游戏状态后重试。',
                            ),
                      style: TextStyle(
                        color: accepted ? null : theme.colorScheme.error,
                      ),
                    ),
                  ),
                Expanded(child: ListView(children: _content().toList())),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ModifierValues extends StatefulWidget {
  const _ModifierValues({
    super.key,
    required this.fields,
    required this.values,
    required this.enabled,
    required this.submit,
  });

  final List<_Fields> fields;
  final _Fields values;
  final bool enabled;
  final Future<bool> Function(_Fields) submit;

  @override
  State<_ModifierValues> createState() => _ModifierValuesState();
}

class _ModifierValuesState extends State<_ModifierValues> {
  final _text = <String, TextEditingController>{};
  final _focus = <String, FocusNode>{};
  final _drafts = <String, String>{};
  bool _submitting = false;
  String? _invalid;

  @override
  void initState() {
    super.initState();
    for (final field in widget.fields) {
      final id = field['key'] as String;
      _text[id] = TextEditingController();
      _focus[id] = FocusNode();
    }
    _sync();
  }

  @override
  void didUpdateWidget(_ModifierValues oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    for (final field in widget.fields) {
      final id = field['key'] as String;
      if (_drafts.containsKey(id) || _focus[id]!.hasFocus) continue;
      final value = widget.values[field['state']]?.toString() ?? '';
      if (_text[id]!.text != value) _text[id]!.text = value;
    }
  }

  Future<void> _apply() async {
    final submitted = Map.of(_drafts);
    final values = <String, int>{};
    for (final MapEntry(:key, :value) in submitted.entries) {
      final text = value.trim();
      final intValue = RegExp(r'^[+-]?\d+$').hasMatch(text)
          ? int.tryParse(text)
          : null;
      if (intValue == null || intValue < -2147483648 || intValue > 2147483647) {
        setState(() => _invalid = key);
        return;
      }
      values[key] = intValue;
    }
    setState(() => _submitting = true);
    final accepted = await widget.submit(values);
    if (!mounted) return;
    setState(() {
      _submitting = false;
      if (accepted) {
        for (final MapEntry(:key, :value) in submitted.entries) {
          if (_drafts[key] == value) _drafts.remove(key);
        }
      }
    });
  }

  @override
  void dispose() {
    for (final controller in _text.values) {
      controller.dispose();
    }
    for (final focus in _focus.values) {
      focus.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final field in widget.fields)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: TextField(
            key: ValueKey(field['key'] as String),
            controller: _text[field['key']],
            focusNode: _focus[field['key']],
            enabled: widget.enabled,
            keyboardType: const TextInputType.numberWithOptions(signed: true),
            inputFormatters: [LengthLimitingTextInputFormatter(12)],
            decoration: InputDecoration(
              labelText: field['label'] as String,
              errorText: _invalid == field['key']
                  ? tr(
                      context,
                      'Enter a 32-bit signed integer.',
                      '请输入 32 位有符号整数。',
                    )
                  : null,
            ),
            onChanged: (value) => setState(() {
              _drafts[field['key'] as String] = value;
              if (_invalid == field['key']) _invalid = null;
            }),
          ),
        ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.tonal(
          onPressed: widget.enabled && !_submitting && _drafts.isNotEmpty
              ? _apply
              : null,
          child: Text(tr(context, 'Apply changes', '应用修改')),
        ),
      ),
    ],
  );
}

class _ModifierCharacters extends StatefulWidget {
  const _ModifierCharacters({
    super.key,
    required this.schema,
    required this.state,
    required this.enabled,
    required this.submit,
  });

  final _Fields schema;
  final _Fields state;
  final bool enabled;
  final Future<bool> Function(Object) submit;

  @override
  State<_ModifierCharacters> createState() => _ModifierCharactersState();
}

class _ModifierCharactersState extends State<_ModifierCharacters> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final prefix = widget.schema['prefix'] as String;
    final sengoku = prefix == 'sr';
    final indexKey = sengoku ? 'charIdx' : 'target';
    final targets =
        <String, ({_Fields target, _Fields values, String label})>{};
    for (final row in _rows(widget.state['${prefix}Characters'])) {
      final index = row[sengoku ? 'charIdx' : 'index'];
      final faction = row['factionIdx'];
      if (index is! int || index < 0 || (sengoku && faction is! int)) continue;
      targets['$faction:$index'] = (
        target: {indexKey: index, if (sengoku) 'factionIdx': faction},
        values: row,
        label: row['name'] as String? ?? '#$index',
      );
    }
    if (targets.isEmpty) {
      return Text(tr(context, 'No character data yet', '暂无角色数据'));
    }
    final entries = {
      'all': (
        target: {...targets.values.first.target, indexKey: -1},
        values: <String, Object?>{},
        label: tr(context, 'All characters', '全体角色'),
      ),
      ...targets,
    };
    final id = entries.containsKey(_selected) ? _selected! : 'all';
    final selected = entries[id]!;
    Future<bool> submit(_Fields values) => widget.submit({
      '${prefix}CharEdit': {
        ...values,
        if (sengoku && values.containsKey('resetAction'))
          'resetAction': values['resetAction'] != 0,
        ...selected.target,
      },
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButton<String>(
          value: id,
          isExpanded: true,
          onChanged: widget.enabled
              ? (id) => setState(() => _selected = id)
              : null,
          items: [
            for (final MapEntry(:key, :value) in entries.entries)
              DropdownMenuItem(value: key, child: Text(value.label)),
          ],
        ),
        _ModifierValues(
          key: ValueKey(id),
          fields: _rows(widget.schema['fields']).toList(),
          values: selected.values,
          enabled: widget.enabled,
          submit: submit,
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.tonal(
            onPressed: widget.enabled
                ? () => submit(_object(widget.schema['boost']))
                : null,
            child: Text(tr(context, 'Boost attributes', '一键强化')),
          ),
        ),
      ],
    );
  }
}

class _ModifierCodes extends StatefulWidget {
  const _ModifierCodes({required this.presets, required this.submit});

  final List<_Fields> presets;
  final Future<bool> Function(String) submit;

  @override
  State<_ModifierCodes> createState() => _ModifierCodesState();
}

class _ModifierCodesState extends State<_ModifierCodes> {
  final _text = TextEditingController();
  bool _empty = false;

  void _run() {
    final code = _text.text
        .trim()
        .replaceFirst(RegExp(r'^"'), '')
        .replaceFirst(RegExp(r'"$'), '')
        .trim();
    setState(() => _empty = code.isEmpty);
    if (code.isNotEmpty) unawaited(widget.submit(code));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: _text,
        decoration: InputDecoration(
          labelText: tr(context, 'Cheat code', '作弊码'),
          errorText: _empty
              ? tr(context, 'Enter a cheat code.', '请输入作弊码。')
              : null,
        ),
        onChanged: (_) {
          if (_empty) setState(() => _empty = false);
        },
        onSubmitted: (_) => _run(),
      ),
      DropdownButton<String>(
        isExpanded: true,
        hint: Text(tr(context, 'Common cheat codes', '常用作弊码')),
        onChanged: (value) => setState(() {
          _text.text = value ?? '';
          _empty = false;
        }),
        items: [
          for (final row in widget.presets)
            DropdownMenuItem(
              value: row['code'] as String,
              child: Text(row['label'] as String),
            ),
        ],
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.tonal(
          onPressed: _run,
          child: Text(tr(context, 'Run', '执行')),
        ),
      ),
    ],
  );
}
