import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

class GameTextSettingsPanel extends StatefulWidget {
  const GameTextSettingsPanel({
    super.key,
    required this.game,
    required this.busy,
    required this.onBusyChanged,
  });

  final GameEntry game;
  final bool busy;
  final ValueChanged<bool> onBusyChanged;

  @override
  State<GameTextSettingsPanel> createState() => _GameTextSettingsPanelState();
}

class _GameTextSettingsPanelState extends State<GameTextSettingsPanel> {
  static int _nextPreviewId = 0;
  Map<String, Object?>? _settings;
  String? _error;
  VoidCallback? _retry;
  String? _pendingEncoding;
  bool _savingEncoding = false;
  bool _fontBusy = false;
  bool _transferBusy = false;
  bool _loading = true;
  String? _previewFamily;

  Map<String, String> get _gameArguments => {
    ...widget.game.folder,
    'runtime': widget.game.runtime,
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final settings = await runtimeChannel.invokeMapMethod<String, Object?>(
        'gameTextSettings',
        _gameArguments,
      );
      if (mounted) setState(() => _settings = settings);
    } on MissingPluginException {
      // Earlier native hosts have no text-settings bridge.
    } on PlatformException catch (error) {
      if (mounted) {
        _showError(error.code, () {
          setState(() {
            _error = null;
            _loading = true;
          });
          unawaited(_load());
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showError(String code, VoidCallback retry) => setState(() {
    _error = code;
    _retry = retry;
  });

  String _errorText(String code) => switch (code) {
    'text_config_invalid' => tr(
      context,
      'The text settings in aether_config.json are invalid.',
      'aether_config.json 中的文本设置无效。',
    ),
    'text_font_invalid' => tr(
      context,
      'Choose a valid TTF or OTF font up to 32 MiB.',
      '请选择有效的 TTF 或 OTF 字体，大小不超过 32 MiB。',
    ),
    'text_encoding_unsupported' => tr(
      context,
      'This engine does not support the selected encoding.',
      '此引擎不支持选中的编码。',
    ),
    'text_transfer_invalid' => tr(
      context,
      'Choose a legacy encoding file exported for this engine.',
      '请选择为此引擎导出的旧版编码文件。',
    ),
    'text_transfer_exists' => tr(
      context,
      'This game already has an encoding choice.',
      '此游戏已有编码设置。',
    ),
    'text_font_missing' => tr(
      context,
      'The configured font could not be read.',
      '无法读取已设置的字体。',
    ),
    _ => tr(context, 'Could not update game text settings.', '无法更新游戏文本设置。'),
  };

  Future<Map<String, Object?>> _write(
    String method,
    Map<String, String> fields,
  ) async {
    return await runtimeChannel.invokeMapMethod<String, Object?>(method, {
          ..._gameArguments,
          ...fields,
        }) ??
        (throw PlatformException(code: 'text_file_access'));
  }

  Future<void> _changeEncoding(String value) async {
    setState(() {
      _pendingEncoding = value;
      _error = null;
    });
    if (_savingEncoding) return;
    setState(() => _savingEncoding = true);
    widget.onBusyChanged(true);
    try {
      while (mounted && _pendingEncoding != null) {
        final selected = _pendingEncoding!;
        try {
          final clearTransfer =
              selected.isEmpty && _settings?['hasLegacyTransfer'] == true;
          final settings = await _write(
            clearTransfer ? 'clearGameTextTransfer' : 'setGameEncoding',
            {if (!clearTransfer) 'encoding': selected},
          );
          if (mounted) setState(() => _settings = settings);
        } on PlatformException catch (error) {
          if (mounted && _pendingEncoding == selected) {
            _showError(error.code, () => unawaited(_changeEncoding(selected)));
          }
        } on MissingPluginException {
          if (mounted) {
            _showError(
              'text_settings_unavailable',
              () => unawaited(_changeEncoding(selected)),
            );
          }
        }
        // A newer selection remains queued while this write completes.
        if (_pendingEncoding == selected) _pendingEncoding = null;
      }
    } finally {
      if (mounted) {
        setState(() => _savingEncoding = false);
        widget.onBusyChanged(false);
      }
    }
  }

  Future<void> _importLegacyTransfer() async {
    if (_transferBusy || widget.busy) return;
    setState(() {
      _transferBusy = true;
      _error = null;
    });
    widget.onBusyChanged(true);
    try {
      final picked = await runtimeChannel.invokeMapMethod<String, String>(
        'chooseGameTextTransfer',
        _gameArguments,
      );
      if (picked == null || !mounted) return;
      final settings = await _write('importGameTextTransfer', {
        'sourcePath': ?picked['path'],
        'sourceBookmark': ?picked['bookmark'],
      });
      if (mounted) setState(() => _settings = settings);
    } on PlatformException catch (error) {
      if (mounted) {
        _showError(error.code, () => unawaited(_importLegacyTransfer()));
      }
    } on MissingPluginException {
      if (mounted) {
        _showError(
          'text_settings_unavailable',
          () => unawaited(_importLegacyTransfer()),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _transferBusy = false);
        widget.onBusyChanged(false);
      }
    }
  }

  Future<void> _changeFont({required bool reset}) async {
    if (_fontBusy || widget.busy) return;
    setState(() {
      _fontBusy = true;
      _error = null;
    });
    widget.onBusyChanged(true);
    try {
      var fields = <String, String>{};
      if (!reset) {
        final picked = await runtimeChannel.invokeMapMethod<String, String>(
          'chooseGameFont',
          _gameArguments,
        );
        if (picked == null || !mounted) return;
        fields = {
          'sourcePath': ?picked['path'],
          'sourceBookmark': ?picked['bookmark'],
        };
      }
      final settings = await _write(
        reset ? 'resetGameFont' : 'importGameFont',
        fields,
      );
      if (mounted) {
        setState(() {
          _settings = settings;
          _previewFamily = null;
        });
      }
    } on PlatformException catch (error) {
      if (mounted) {
        _showError(error.code, () => unawaited(_changeFont(reset: reset)));
      }
    } on MissingPluginException {
      if (mounted) {
        _showError(
          'text_settings_unavailable',
          () => unawaited(_changeFont(reset: reset)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _fontBusy = false);
        widget.onBusyChanged(false);
      }
    }
  }

  Future<void> _preview() async {
    setState(() {
      _fontBusy = true;
      _error = null;
    });
    try {
      final bytes = await runtimeChannel.invokeMethod<Uint8List>(
        'gameFontPreview',
        _gameArguments,
      );
      if (bytes == null || bytes.isEmpty) {
        throw PlatformException(code: 'text_font_missing');
      }
      final family = 'AetherGameFontPreview${_nextPreviewId++}';
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      if (mounted) setState(() => _previewFamily = family);
    } catch (_) {
      if (mounted) _showError('text_font_missing', () => unawaited(_preview()));
    } finally {
      if (mounted) setState(() => _fontBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final legacyEncoding = settings?['legacyEncoding'] as String? ?? '';
    final savedEncoding = settings?['encoding'] as String? ?? '';
    final encoding =
        _pendingEncoding ?? (legacyEncoding.isEmpty ? savedEncoding : null);
    final encodings =
        (settings?['encodings'] as List?)?.whereType<String>().toList() ?? [];
    final hasEncoding = encodings.length > 1;
    final hasFont = settings != null && settings['supportsFont'] != false;
    final font = settings?['fontName'] as String? ?? '';
    final fontMissing = settings?['fontAvailable'] == false;
    final busy = widget.busy || _fontBusy || _transferBusy;
    if (!hasEncoding && !hasFont && !_loading && _error == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (hasEncoding) ...[
          Text(
            tr(context, 'Text encoding', '文本编码'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          DropdownButton<String>(
            key: const Key('game-text-encoding'),
            isExpanded: true,
            value: encodings.contains(encoding) ? encoding : null,
            hint: legacyEncoding.isEmpty
                ? null
                : Text(
                    tr(
                      context,
                      'From the old library ($legacyEncoding)',
                      '沿用旧游戏库（$legacyEncoding）',
                    ),
                  ),
            items: [
              for (final code in encodings)
                DropdownMenuItem(
                  value: code,
                  child: Text(
                    code.isEmpty
                        ? tr(context, 'Automatic (game default)', '自动（游戏默认）')
                        : code,
                  ),
                ),
            ],
            onChanged: busy && !_savingEncoding
                ? null
                : (value) {
                    if (value != null && value != encoding) {
                      unawaited(_changeEncoding(value));
                    }
                  },
          ),
          if (settings?['canImportLegacyTransfer'] == true)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: busy ? null : _importLegacyTransfer,
                child: Text(tr(context, 'Import legacy encoding', '导入旧版编码')),
              ),
            ),
        ],
        if (hasFont) ...[
          Text(
            tr(context, 'Game font', '游戏字体'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(font.isEmpty ? tr(context, 'Default font', '默认字体') : font),
          if (fontMissing)
            Text(
              tr(
                context,
                'This font is missing. Choose another font or use the default.',
                '找不到此字体。请选择其他字体或恢复默认。',
              ),
            ),
          Wrap(
            children: [
              TextButton(
                onPressed: busy ? null : () => _changeFont(reset: false),
                child: Text(tr(context, 'Choose font file', '选择字体文件')),
              ),
              if (font.isNotEmpty)
                TextButton(
                  onPressed: busy ? null : () => _changeFont(reset: true),
                  child: Text(tr(context, 'Use default font', '恢复默认字体')),
                ),
              if (font.isNotEmpty && !fontMissing && _previewFamily == null)
                TextButton(
                  onPressed: busy ? null : _preview,
                  child: Text(tr(context, 'Preview font', '预览字体')),
                ),
            ],
          ),
          if (_previewFamily case final String family)
            Text(
              '你好，世界。物語の続きを。\nThe story continues. 0123456789',
              style: Theme.of(context).textTheme.titleLarge!.copyWith(
                fontFamily: family,
                fontWeight: FontWeight.normal,
              ),
            ),
        ],
        if (hasEncoding || hasFont)
          Text(
            tr(
              context,
              'Applies the next time this game starts.',
              '下次启动此游戏时生效。',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (_loading || _fontBusy || _transferBusy || _savingEncoding)
          const LinearProgressIndicator(),
        if (_error case final code?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_errorText(code)),
            trailing: TextButton(
              onPressed: busy ? null : _retry,
              child: Text(tr(context, 'Retry', '重试')),
            ),
          ),
      ],
    );
  }
}
