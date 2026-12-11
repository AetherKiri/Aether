import 'dart:async';
import 'dart:collection';

import 'package:aether_ios_tab_bar/aether_ios_tab_bar.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'astryx.dart';
import 'archive_import_dialog.dart';
import 'game_details_page.dart';
import 'legacy_game_cards_page.dart';
import 'library_page.dart';
import 'runtime_cache.dart';
import 'runtime_diagnostics.dart';
import 'runtime_player.dart';
import 'settings_page.dart';
import 'runtime_platform.dart';
import 'shell_model.dart';
import 'media_library_page.dart';
import 'dedicated_player_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  initializeRuntimePlatform();
  runApp(const AetherPlayerApp());
}

typedef _GamePlaybackEdit = ({GamePlaybackOverrides value, int revision});

enum _GameImportKind { folder, archive, godotCards }

class _LibraryNavigatorObserver extends NavigatorObserver {
  _LibraryNavigatorObserver(this.onReturn);

  final VoidCallback onReturn;
  bool atHome = false;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    atHome = topRoute.isFirst;
    if (atHome) onReturn();
  }
}

class AetherPlayerApp extends StatefulWidget {
  const AetherPlayerApp({super.key, this.chooseFolder});

  final Future<String?> Function()? chooseFolder;

  @override
  State<AetherPlayerApp> createState() => _AetherPlayerAppState();
}

class _AetherPlayerAppState extends State<AetherPlayerApp> {
  static const _phoneWidth = 700.0;
  static const _flutterTabHeight = 44.0;
  static const _flutterTabPadding = EdgeInsets.fromLTRB(8, 4, 8, 8);
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _diagnostics = RuntimeDiagnostics();
  final _coverRevisions = <String, int>{};
  final _settingsStorage = PageStorageBucket();
  final _paneKey = GlobalKey();
  final _visitedPages = {ShellPage.games};
  final _pendingGamePlayback = <String, _GamePlaybackEdit>{};
  int _gamePlaybackRevision = 0;
  ShellData _data = const ShellData();
  List<String> _nativeSessions = const [];
  FrameEnhancementCapabilities _frameEnhancementCapabilities =
      const FrameEnhancementCapabilities();
  final _availableDedicatedPlayers = <String>{};
  String? _appVersion;
  RuntimeCacheStatus _runtimeCache = emptyCacheStatus;
  ShellPreferences _preferences = const ShellData().preferences;
  Future<void> _saveTail = Future.value();
  Timer? _settingsSaveTimer;
  Timer? _gamePlaybackTimer;
  bool _settingsSaveFailed = false;
  ShellPage _page = ShellPage.games;
  bool _settingsDetailsOpen = false;
  GameEntry? _playing;
  bool _railExpanded = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _busy = false;
  bool _importing = false;
  bool _copyingGamesFromFiles = false;
  bool? _androidGameArchives;
  bool? _pendingCards;
  int _displayRevision = 0;
  bool _nativeGlassAvailable = false;
  bool _frontCameraOnRight = false;
  late final AppLifecycleListener _lifecycle;
  late final _libraryNavigator = _LibraryNavigatorObserver(_requestGameImports);
  bool _gameImportsRequested = false;
  bool _drainingGameImports = false;
  final _pendingGameImports = Queue<Map<String, String>>();
  final _extractedGameImports = <String, Map<String, String>>{};
  final _gameImportsToAcknowledge = <String>{};
  StreamSubscription<bool>? _cameraPosition;
  List<Uint8List>? _tabImages;

  bool get _libraryBusy => _busy || _loading || _loadFailed;
  bool get _acceptsGameImports =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  bool get _canDrainGameImports =>
      mounted &&
      !_libraryBusy &&
      _runtimeCache.running == null &&
      _playing == null &&
      _libraryNavigator.atHome &&
      _libraryNavigator.navigator?.mounted == true &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  bool get _settingsDetailActive =>
      _page == ShellPage.settings && _settingsDetailsOpen;

  @override
  void initState() {
    super.initState();
    if (_acceptsGameImports) {
      gameImportChannel.setMethodCallHandler((call) async {
        if (call.method == 'gameImportAvailable') _requestGameImports();
      });
      saveSyncChannel.setMethodCallHandler((call) async {
        if (call.method != 'warning') return;
        if (call.arguments case final String message) {
          _diagnostics.record('storage', 'sync_warning', failed: true);
          _notify(message);
        }
      });
    }
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
          unawaited(_loadNativeSessions());
        }
        _requestGameImports();
      },
      onInactive: () {
        _flushPendingSettings();
        if (_gamePlaybackTimer != null) _flushGamePlayback();
      },
    );
    unawaited(_load());
    unawaited(_loadNativeSessions());
    if (supportsNativeGameOutputResolution) {
      unawaited(_loadFrameEnhancementCapabilities());
    }
    for (final player in dedicatedPlayers.entries) {
      unawaited(_loadDedicatedPlayer(player.key, player.value.viewType));
    }
    unawaited(_loadAppVersion());
    unawaited(_loadTabImages());
  }

  @override
  void dispose() {
    _flushPendingSettings();
    if (_gamePlaybackTimer != null) _flushGamePlayback();
    _lifecycle.dispose();
    if (_acceptsGameImports) {
      gameImportChannel.setMethodCallHandler(null);
      saveSyncChannel.setMethodCallHandler(null);
    }
    unawaited(_cameraPosition?.cancel());
    _diagnostics.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await ShellData.load();
      final androidArchives =
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? await _androidArchiveImportAvailable()
          : null;
      if (mounted) {
        setState(() {
          _data = data;
          _androidGameArchives = androidArchives;
          _preferences = data.preferences;
          _loadFailed = false;
          _loading = false;
        });
        _requestGameImports();
      }
    } catch (error) {
      debugPrint('Could not load the game library and settings: $error');
      if (mounted) {
        _diagnostics.record(
          'library',
          'library_read_failed',
          failed: true,
          data: {
            'code': error is PlatformException ? error.code : 'invalid_library',
          },
        );
        setState(() {
          _loadFailed = true;
          _loading = false;
        });
      }
    }
  }

  void _retryLoad() {
    if (_loading) return;
    setState(() => _loading = true);
    unawaited(_load());
  }

  Future<void> _loadTabImages() async {
    if (!await IosTabBar.isAvailable() || !mounted) return;
    setState(() => _nativeGlassAvailable = true);
    _cameraPosition = IosTabBar.frontCameraOnRight.listen((onRight) {
      if (_frontCameraOnRight != onRight) {
        setState(() => _frontCameraOnRight = onRight);
      }
    });
    try {
      final icons = await Future.wait([
        for (final page in ShellPage.values) AstryxIcon.tabImage(page.icon),
        for (final page in ShellPage.values)
          AstryxIcon.tabImage('${page.icon}_selected'),
      ]);
      if (mounted) setState(() => _tabImages = icons);
    } catch (error) {
      debugPrint('Could not prepare the iOS tab bar icons: $error');
    }
  }

  Future<void> _loadNativeSessions() async {
    try {
      final sessions = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      if (mounted && sessions != null) {
        setState(() => _nativeSessions = sessions);
      }
    } on MissingPluginException {
      // Native sessions are introduced independently on each platform.
    } on PlatformException catch (error) {
      debugPrint('Could not read the available game sessions: ${error.code}');
    }
  }

  Future<void> _loadFrameEnhancementCapabilities() async {
    try {
      final data = await runtimeChannel.invokeMapMethod<Object?, Object?>(
        'frameEnhancementCapabilities',
      );
      if (!mounted) return;
      setState(() {
        _frameEnhancementCapabilities = FrameEnhancementCapabilities.fromJson(
          data,
        );
      });
    } on MissingPluginException {
      // A host predating frame enhancement has no selectable effects.
    } on PlatformException catch (error) {
      debugPrint('Could not read frame enhancement capability: ${error.code}');
    }
  }

  Future<void> _loadDedicatedPlayer(String runtime, String viewType) async {
    try {
      final available = await MethodChannel(
        viewType,
      ).invokeMethod<bool>('available');
      if (mounted && available == true) {
        setState(() => _availableDedicatedPlayers.add(runtime));
      }
    } on MissingPluginException {
      // Dedicated players are registered by their platform runners.
    } on PlatformException catch (error) {
      debugPrint('Could not read $runtime capability: ${error.code}');
    }
  }

  Future<void> _loadAppVersion() async {
    try {
      final version = await runtimeChannel.invokeMethod<String>('appVersion');
      if (mounted) setState(() => _appVersion = version);
    } on MissingPluginException {
      // Platforms without a native host have no bundle version to report.
    } on PlatformException catch (error) {
      debugPrint('Could not read the app version: ${error.code}');
    }
  }

  void _notify(String message, {SnackBarAction? action}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _messenger.currentContext;
      if (!mounted || context == null) return;
      final media = MediaQuery.of(context);
      final landscape =
          Theme.of(context).platform == TargetPlatform.iOS &&
          media.orientation == Orientation.landscape;
      final width = context.size?.width ?? media.size.width;
      final phone =
          _playing == null &&
          !_settingsDetailActive &&
          !landscape &&
          width - media.padding.horizontal < _phoneWidth;
      final tabInset = switch ((phone, _tabImages != null)) {
        (true, false) => _flutterTabHeight + _flutterTabPadding.vertical + 1,
        (true, true) when media.viewInsets.bottom == 0 => IosTabBar.height,
        _ => 0.0,
      };
      _messenger.currentState
        ?..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            action: action,
            behavior: SnackBarBehavior.floating,
            margin: EdgeInsets.fromLTRB(16, 0, 16, 8 + tabInset),
          ),
        );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _navigate(ShellPage page) {
    if (_page == page) return;
    if (_settingsDetailActive) _messenger.currentState?.removeCurrentSnackBar();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _page = page;
      _visitedPages.add(page);
    });
  }

  void _setSettingsDetailsOpen(bool open) {
    if (!open) _messenger.currentState?.removeCurrentSnackBar();
    setState(() => _settingsDetailsOpen = open);
  }

  Future<void> _runCacheOperation(RuntimeCacheOperation operation) async {
    if (_runtimeCache.running != null) return;
    setState(() {
      _runtimeCache = (
        bytes: null,
        running: operation,
        failed: null,
        errorCode: null,
      );
    });
    final status = await runRuntimeCache(operation);
    if (!mounted) return;
    if (status.failed != null) {
      _diagnostics.record(
        'storage',
        'cache_failed',
        failed: true,
        data: {'operation': operation.name, 'code': status.errorCode},
      );
    }
    setState(() => _runtimeCache = status);
    _requestGameImports();
  }

  Future<bool> _confirm(
    BuildContext context,
    String title,
    String body,
    String action,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr(context, 'Cancel', '取消')),
            ),
            AstryxButton(
              primary: true,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  bool get _folderOnlyImport =>
      kIsWeb ||
      !(_androidGameArchives ?? !runtimeIsAndroid) ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.windows;

  bool get _supportsGodotCardImport =>
      !kIsWeb &&
      const {
        TargetPlatform.macOS,
        TargetPlatform.iOS,
        TargetPlatform.android,
      }.contains(defaultTargetPlatform);

  Future<bool?> _androidArchiveImportAvailable() async {
    try {
      return await runtimeChannel.invokeMethod<bool>('gameArchivesAvailable');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint(
        'Could not read Android archive import capability: ${error.code}',
      );
      return null;
    }
  }

  Future<void> _import(BuildContext context) async {
    if (_libraryBusy) return;
    setState(() => _busy = true);
    try {
      Map<String, String>? folder;
      if (widget.chooseFolder case final choose?) {
        final path = await choose();
        folder = path == null ? null : {'path': path};
      } else {
        final directArchives = (kIsWeb || defaultTargetPlatform == TargetPlatform.linux) &&
            _nativeSessions.contains('kirikiri');
        final archives = !_folderOnlyImport || directArchives;
        final kind = !archives && !_supportsGodotCardImport
            ? _GameImportKind.folder
            : await showDialog<_GameImportKind>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: Text(tr(context, 'Import game', '导入游戏')),
                  children: [
                    SimpleDialogOption(
                      onPressed: () =>
                          Navigator.pop(context, _GameImportKind.folder),
                      child: Text(tr(context, 'Game folder', '游戏目录')),
                    ),
                    if (archives)
                      SimpleDialogOption(
                        onPressed: () =>
                            Navigator.pop(context, _GameImportKind.archive),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              directArchives
                                  ? tr(
                                      context,
                                      'KiriKiri XP3 archive',
                                      '吉里吉里 XP3 封包',
                                    )
                                  : tr(context, 'Compressed archive', '压缩包'),
                            ),
                            if (_androidGameArchives == true)
                              Text(
                                tr(
                                  context,
                                  'For a split archive, select all parts together.',
                                  '分卷压缩包请一次选中全部分卷。',
                                ),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                    if (_supportsGodotCardImport)
                      SimpleDialogOption(
                        onPressed: () =>
                            Navigator.pop(context, _GameImportKind.godotCards),
                        child: Text(
                          tr(context, 'Godot game cards', 'Godot 游戏卡片'),
                        ),
                      ),
                  ],
                ),
              );
        if (kind == null || !context.mounted) return;
        if (kind == _GameImportKind.godotCards) {
          await _importLegacyGameCards(context);
          return;
        }
        final archive = kind == _GameImportKind.archive;
        folder = await runtimeChannel.invokeMapMethod<String, String>(
          archive ? 'chooseArchive' : 'chooseFolder',
        );
        if (archive && !directArchives && folder != null) {
          final selection = folder;
          try {
            if (!context.mounted) return;
            folder = await _showArchiveImport(context, selection);
          } finally {
            if (selection['archiveToken'] case final token?) {
              try {
                await runtimeChannel.invokeMethod<void>(
                  'discardGameArchive',
                  token,
                );
              } on MissingPluginException {
                // The Android activity also releases archive selections when it detaches.
              } on PlatformException catch (error) {
                debugPrint(
                  'Could not discard Android archive selection: ${error.code}',
                );
              }
            }
          }
        }
      }
      if (folder == null || !context.mounted) return;
      await _registerImportedGame(context, folder);
    } on PlatformException catch (error) {
      if (mounted) {
        _diagnostics.record(
          'library',
          'import_failed',
          failed: true,
          data: {'code': error.code},
        );
        _notify(
          error.code == 'game_cards_invalid' && context.mounted
              ? tr(
                  context,
                  'Could not read the Godot game cards.',
                  '无法读取 Godot 游戏卡片。',
                )
              : error.message ?? error.code,
        );
      }
    } finally {
      _finishLibraryOperation();
      _requestGameImports();
    }
  }

  Future<Map<String, String>?> _showArchiveImport(
    BuildContext context,
    Map<String, String> selection,
  ) => showDialog<Map<String, String>>(
    context: context,
    barrierDismissible: false,
    builder: (context) =>
        ArchiveImportDialog(selection: selection, games: _data.games),
  );

  void _finishLibraryOperation() {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _importing = false;
    });
  }

  void _requestGameImports() {
    if (!_acceptsGameImports) return;
    _gameImportsRequested = true;
    if (_drainingGameImports || !_canDrainGameImports) return;
    _drainingGameImports = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_drainGameImports());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _drainGameImports() async {
    final attempted = <String>{};
    try {
      while (_canDrainGameImports) {
        if (_pendingGameImports.isEmpty) {
          if (!_gameImportsRequested) break;
          _gameImportsRequested = false;
          final events = await gameImportChannel
              .invokeListMethod<Map<Object?, Object?>>('takeGameImportEvents');
          if (!mounted) return;
          _pendingGameImports.addAll(
            events?.map((event) => event.cast<String, String>()) ?? const [],
          );
          // A picker or player may have opened while the native reply was in flight.
          if (_pendingGameImports.isEmpty || !_canDrainGameImports) continue;
        }
        final event = _pendingGameImports.removeFirst();
        if (event case {
          'status': 'complete',
          'path': final String path,
        } when !attempted.add(path)) {
          continue;
        }
        await _handleGameImport(event);
      }
    } on MissingPluginException {
      // Older iOS hosts do not expose copied-item imports.
    } on PlatformException catch (error) {
      if (mounted) _recordGameImportFailure(error.code);
    } finally {
      _drainingGameImports = false;
      if (mounted &&
          (_gameImportsRequested || _pendingGameImports.isNotEmpty)) {
        _requestGameImports();
      }
    }
  }

  Future<void> _handleGameImport(Map<String, String> event) async {
    final context = _libraryNavigator.navigator?.context;
    if (context == null || !context.mounted) return;
    final status = event['status'];
    if (status == 'progress') {
      final copying = event['active'] == 'true';
      if (_copyingGamesFromFiles != copying) {
        setState(() => _copyingGamesFromFiles = copying);
      }
      return;
    }
    if (status == 'error') {
      _reportGameImportFailure(context, 'ios_import_failed');
    }
    if (status != 'complete') return;
    final path = event['path'];
    final directFile = event['directFile'];
    final archive = event['archive'] == 'true';
    if (path == null || path.isEmpty) {
      _reportGameImportFailure(context, 'invalid_game_import');
      return;
    }
    if (!_gameImportsToAcknowledge.contains(path)) {
      if (path.length < 2 ||
          !path.startsWith('/') ||
          path.contains('\u0000') ||
          (directFile != null &&
              (archive ||
                  directFile.isEmpty ||
                  directFile.contains('\\') ||
                  directFile != path.substring(path.lastIndexOf('/') + 1)))) {
        _reportGameImportFailure(context, 'invalid_game_import');
      } else if (!await _registerGameImport(
        context,
        path,
        directFile,
        archive,
      )) {
        return;
      }
      _gameImportsToAcknowledge.add(path);
    }
    if (!mounted) return;
    try {
      await gameImportChannel.invokeMethod<void>('ackGameImportEvent', path);
      _gameImportsToAcknowledge.remove(path);
      _extractedGameImports.remove(path);
    } on PlatformException catch (error) {
      if (context.mounted) {
        _reportGameImportFailure(context, error.code, retry: true);
      }
    }
  }

  Future<bool> _registerGameImport(
    BuildContext context,
    String path,
    String? directFile,
    bool archive,
  ) async {
    if (_data.games.any((game) => game.path == path)) return true;
    try {
      setState(() => _busy = true);
      Map<String, String>? location = {'path': path, 'directFile': ?directFile};
      if (archive) {
        location =
            _extractedGameImports[path] ??
            await _showArchiveImport(context, location);
        if (location != null) _extractedGameImports[path] = location;
      }
      if (!mounted || !context.mounted) return false;
      if (location != null) {
        await _registerImportedGame(context, location, requireSave: true);
      }
      // A dismissed or terminal archive dialog leaves its copied archive intact.
      return mounted;
    } on PlatformException catch (error) {
      final permanent = error.code == 'game_import_failed';
      if (context.mounted) {
        _reportGameImportFailure(context, error.code, retry: !permanent);
      }
      return permanent;
    } finally {
      _finishLibraryOperation();
    }
  }

  void _recordGameImportFailure(String code) => _diagnostics.record(
    'library',
    'import_failed',
    failed: true,
    data: {'code': code},
  );

  void _reportGameImportFailure(
    BuildContext context,
    String code, {
    bool retry = false,
  }) {
    if (!mounted || !context.mounted) return;
    _recordGameImportFailure(code);
    _notify(
      retry
          ? tr(context, 'Could not finish the Files import.', '无法完成文件导入。')
          : tr(context, 'Could not import the game from Files.', '无法从文件导入游戏。'),
      action: retry
          ? SnackBarAction(
              label: tr(context, 'Retry', '重试'),
              onPressed: _requestGameImports,
            )
          : null,
    );
  }

  Future<void> _importLegacyGameCards(BuildContext context) async {
    final values = await runtimeChannel.invokeListMethod<Object?>(
      'readLegacyGameCards',
    );
    if (values == null || !context.mounted) return;
    final cards = values.map(LegacyGameCard.fromNative).nonNulls.toList();
    if (cards.isEmpty) {
      _notify(tr(context, 'This file contains no game cards.', '文件中没有游戏卡片。'));
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => LegacyGameCardsPage(
          cards: cards,
          linkCard: (context, card) async {
            final folder = await runtimeChannel.invokeMapMethod<String, String>(
              'chooseFolder',
            );
            if (folder == null || !context.mounted) {
              return LegacyCardLink.cancelled;
            }
            try {
              return await _registerImportedGame(
                context,
                folder,
                legacyCard: card,
              );
            } finally {
              if (mounted) setState(() => _importing = false);
            }
          },
        ),
      ),
    );
  }

  Future<LegacyCardLink> _registerImportedGame(
    BuildContext context,
    Map<String, String> folder, {
    LegacyGameCard? legacyCard,
    bool requireSave = false,
  }) async {
    final root = folder['path'];
    if (root == null || !mounted) return LegacyCardLink.cancelled;
    if (legacyCard?.invalidLaunchFile == true) {
      throw PlatformException(code: 'entry_outside_game');
    }
    final legacyEntry = legacyCard?.directFile;
    final directFile = legacyEntry ?? folder['directFile'];
    final Map<String, String> location;
    final String path;
    if (legacyEntry != null) {
      final file = await _validatePortableGameEntry(folder, legacyEntry);
      if (file != legacyEntry) {
        throw PlatformException(code: 'entry_outside_game');
      }
      if (!mounted) return LegacyCardLink.cancelled;
      path = root.endsWith('/') ? '$root$file' : '$root/$file';
      location = {...folder, 'path': path, 'directFile': file};
    } else {
      path = root;
      location = folder;
    }
    final existing = _data.games.where((game) => game.path == path).firstOrNull;
    if (legacyCard != null && existing != null) {
      final bookmark = location['bookmark'];
      if ((bookmark != null && bookmark != existing.bookmark) ||
          (directFile != null && directFile != existing.directFile)) {
        final saved = await _save(
          (current) => current.copyWith(
            games: [
              for (final game in current.games)
                if (game.path == path)
                  game.copyWith(bookmark: bookmark, directFile: directFile)
                else
                  game,
            ],
          ),
          notifyOnFailure: false,
        );
        if (!saved) throw PlatformException(code: 'game_cards_save_failed');
      }
      return LegacyCardLink.alreadyPresent;
    }
    setState(() => _importing = true);
    _diagnostics.record('library', 'import_started');
    String? launchFile = directFile == null ? legacyCard?.launchFile : null;
    if (launchFile != null && launchFile.isNotEmpty) {
      launchFile = await _validatePortableGameEntry(folder, launchFile);
    }
    final startupScript = directFile == null
        ? existing?.startupScript ?? legacyCard?.startupScript ?? ''
        : '';
    final previousRuntime = existing?.runtime;
    final details = await runtimeChannel
        .invokeMapMethod<String, Object?>('inspect', {
          ...location,
          if (startupScript.isNotEmpty) 'startupScript': startupScript,
          if (previousRuntime != null &&
              !kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.android ||
                  defaultTargetPlatform == TargetPlatform.iOS ||
                  defaultTargetPlatform == TargetPlatform.macOS ||
                  defaultTargetPlatform == TargetPlatform.linux))
            'previousRuntime': previousRuntime,
        });
    if (!mounted) return LegacyCardLink.cancelled;
    final old = _data.games.where((game) => game.path == path).firstOrNull;
    final game = GameEntry.fromJson({
      ...?details,
      ...location,
      'lastPlayed': old?.lastPlayed ?? legacyCard?.lastPlayed ?? 0,
      'playDurationSeconds':
          old?.playDurationSeconds ?? legacyCard?.playDurationSeconds ?? 0,
      'title': ?(old?.title ?? legacyCard?.title),
      if (directFile == null)
        'launchFile': ?(old?.launchFile ?? launchFile)
      else
        'launchFile': null,
      if (startupScript.isNotEmpty)
        'startupScript': old?.startupScript ?? startupScript,
      'lastSaveBackup': ?old?.lastSaveBackup,
      if ((_pendingGamePlayback[path]?.value ?? old?.playback)
          case final playback?)
        'playback': playback.toJson(),
    });
    if (details == null || game == null) {
      _diagnostics.record(
        'library',
        'import_failed',
        failed: true,
        data: {'code': 'no_game_metadata'},
      );
      if (legacyCard != null) {
        throw PlatformException(code: 'no_game_metadata');
      }
      if (context.mounted) {
        _notify(
          tr(context, 'Could not read the game information.', '无法读取游戏信息。'),
        );
      }
      return LegacyCardLink.cancelled;
    }
    var alreadyPresent = false;
    final saved = await _save((current) {
      if (legacyCard != null &&
          current.games.any((entry) => entry.path == path)) {
        alreadyPresent = true;
        return current;
      }
      return current.copyWith(
        games: [
          for (final entry in current.games)
            if (entry.path != path) entry,
          game.copyWith(
            playDurationSeconds: current.games
                .where((entry) => entry.path == path)
                .firstOrNull
                ?.playDurationSeconds,
          ),
        ],
      );
    }, notifyOnFailure: legacyCard == null && !requireSave);
    if (!mounted) return LegacyCardLink.cancelled;
    if (alreadyPresent) return LegacyCardLink.alreadyPresent;
    final canPlay =
        directFile != null && dedicatedPlayers.containsKey(game.runtime)
        ? _availableDedicatedPlayers.contains(game.runtime)
        : details['canPlay'];
    if (saved) {
      _diagnostics.record(
        'library',
        'import_completed',
        data: {
          'runtime': game.runtime,
          'reason': details['routeReason'],
          'canPlay': canPlay,
          'reimported': old != null,
        },
      );
      if (old != null) _coverChanged(path);
    }
    if (saved && canPlay == false && context.mounted) {
      _notify(
        tr(
          context,
          'Added to the library. The player for this game is unavailable in this build.',
          '已加入游戏库。当前构建暂未提供此游戏的播放器。',
        ),
      );
    }
    if (!saved && legacyCard != null) {
      throw PlatformException(code: 'game_cards_save_failed');
    }
    if (!saved && requireSave) {
      throw PlatformException(code: 'queued_import_save_failed');
    }
    return saved ? LegacyCardLink.added : LegacyCardLink.cancelled;
  }

  Future<String> _validatePortableGameEntry(
    Map<String, String> folder,
    String entry,
  ) async {
    final selection = await runtimeChannel.invokeMapMethod<String, String>(
      'validateLaunchFile',
      {...folder, 'portableEntry': entry},
    );
    if (selection case {
      'reason': '',
      'launchFile': final String file,
    } when file.isNotEmpty) {
      return file;
    }
    final reason = selection?['reason'];
    throw PlatformException(
      code: reason == null || reason.isEmpty ? 'entry_missing' : reason,
    );
  }

  Future<bool> _save(
    ShellData Function(ShellData) update, {
    bool notifyOnFailure = true,
  }) {
    // Settings and the library share a document. Build each write from the
    // last successful one, including when a preference changes during a save.
    final write = _saveTail.then((_) async {
      try {
        final next = update(_data);
        if (identical(next, _data)) return true;
        await next.save();
        _data = next;
        if (mounted) setState(() {});
        return true;
      } catch (error) {
        debugPrint('Could not save the game library and settings: $error');
        if (mounted) {
          _diagnostics.record(
            'library',
            'library_write_failed',
            failed: true,
            data: {
              'code': error is PlatformException ? error.code : 'write_failed',
            },
          );
        }
        if (notifyOnFailure) {
          _notify(
            error is PlatformException
                ? error.message ?? error.code
                : 'Could not save the game library.',
          );
        }
        return false;
      }
    });
    _saveTail = write.then<void>((_) {});
    return write;
  }

  void _changeDisplay(bool cards) {
    if (_loading || _loadFailed || (_pendingCards ?? _data.cards) == cards) {
      return;
    }
    setState(() => _pendingCards = cards);
    unawaited(_saveDisplay(cards));
  }

  Future<void> _saveDisplay(bool cards) async {
    final revision = ++_displayRevision;
    final saved = await _save(
      (current) => revision != _displayRevision || current.cards == cards
          ? current
          : current.copyWith(cards: cards),
      notifyOnFailure: false,
    );
    if (!mounted || revision != _displayRevision) return;
    if (saved) {
      setState(() => _pendingCards = null);
    } else if (_messenger.currentContext case final context?
        when context.mounted) {
      _notify(
        tr(
          context,
          'Could not save the library view. Your choice is still active.',
          '无法保存游戏库视图，本次选择仍然生效。',
        ),
        action: SnackBarAction(
          label: tr(context, 'Retry', '重试'),
          onPressed: () {
            if (revision == _displayRevision) unawaited(_saveDisplay(cards));
          },
        ),
      );
    }
  }

  Future<bool> _remove(BuildContext context, GameEntry game) async {
    if (_libraryBusy) return false;
    final confirmed = await _confirm(
      context,
      tr(context, 'Remove from library?', '从游戏库移除？'),
      tr(
        context,
        'The original files in “${game.title}” will be kept.',
        '「${game.title}」的原文件会保留。',
      ),
      tr(context, 'Remove', '移除'),
    );
    if (!mounted || !confirmed || _libraryBusy) return false;
    setState(() => _busy = true);
    final saved = await _save(
      (current) => current.copyWith(
        games: current.games.where((entry) => entry.path != game.path).toList(),
      ),
    );
    _finishLibraryOperation();
    _requestGameImports();
    if (saved) _pendingGamePlayback.remove(game.path);
    return saved;
  }

  void _coverChanged(String path) {
    if (!mounted) return;
    setState(
      () => _coverRevisions.update(
        path,
        (revision) => revision + 1,
        ifAbsent: () => 1,
      ),
    );
  }

  void _playGame(BuildContext context, GameEntry game) {
    if (dedicatedPlayers.containsKey(game.runtime) &&
        !_availableDedicatedPlayers.contains(game.runtime)) {
      _notify(
        tr(
          context,
          'This ${game.engineLabel} project is unavailable in this build.',
          '当前构建无法运行此 ${game.engineLabel} 项目。',
        ),
      );
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _playing = game);
  }

  void _finishGame(String? message) {
    setState(() => _playing = null);
    if (message != null) _notify(message);
    _requestGameImports();
  }

  void _showGameDetails(BuildContext context, GameEntry game) {
    FocusManager.instance.primaryFocus?.unfocus();
    void start(GameEntry selected) {
      Navigator.of(context).pop();
      _playGame(context, selected);
    }

    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (context) => GameDetailsPage(
                game: game.copyWith(
                  playback: _pendingGamePlayback[game.path]?.value,
                ),
                diagnostics: _diagnostics,
                appPlayback: _preferences.playback,
                frameEnhancementCapabilities:
                    dedicatedPlayers.containsKey(game.runtime)
                    ? const FrameEnhancementCapabilities()
                    : _frameEnhancementCapabilities,
                changePlayback: (value) =>
                    _changeGamePlayback(game.path, value),
                backgroundEffects: _preferences.appearance.backgroundEffects,
                startGame:
                    ((kIsWeb && game.path.startsWith('/webgames/')) ||
                        _availableDedicatedPlayers.contains(game.runtime) ||
                        _nativeSessions.contains(game.runtime))
                    ? start
                    : null,
                startQlieGame: _nativeSessions.contains('qlie') ? start : null,
                removeGame: () => _remove(context, game),
                coverChanged: () => _coverChanged(game.path),
                rename: (title) => _updateGame(
                  game,
                  (current) => current.copyWith(title: title),
                ),
                recordSaveBackup: (id) => _updateGame(
                  game,
                  (current) => current.copyWith(lastSaveBackup: id),
                ),
                setLaunchFile: (file) => _updateGame(
                  game,
                  (current) => current.copyWith(launchFile: file),
                ),
                setStartupScript: (script) => _updateGame(
                  game,
                  (current) =>
                      current.copyWith(runtime: 'qlie', startupScript: script),
                ),
              ),
            ),
          )
          .whenComplete(() {
            if (_gamePlaybackTimer != null) _flushGamePlayback();
          }),
    );
  }

  Future<bool> _updateGame(
    GameEntry game,
    GameEntry Function(GameEntry) update,
  ) async {
    if (_libraryBusy) return false;
    setState(() => _busy = true);
    try {
      return await _save(
        (current) => current.copyWith(
          games: current.games
              .map((entry) => entry.path == game.path ? update(entry) : entry)
              .toList(),
        ),
      );
    } finally {
      _finishLibraryOperation();
      _requestGameImports();
    }
  }

  Future<void> _recordPlay(GameEntry game) async {
    await _save(
      (current) => current.copyWith(
        games: [
          for (final entry in current.games)
            if (entry.path == game.path) entry.played() else entry,
        ],
      ),
    );
  }

  Future<bool> _recordPlayTime(GameEntry game, int seconds) => _save(
    (current) => current.copyWith(
      games: [
        for (final entry in current.games)
          if (entry.path == game.path)
            entry.copyWith(
              playDurationSeconds: entry.playDurationSeconds + seconds,
            )
          else
            entry,
      ],
    ),
    notifyOnFailure: false,
  );

  void _reportPlayTimeFailure(VoidCallback retry) {
    final context = _messenger.currentContext;
    if (!mounted || context == null) return;
    _notify(
      tr(context, 'Could not save play time.', '无法保存游玩时长。'),
      action: SnackBarAction(
        label: tr(context, 'Retry', '重试'),
        onPressed: retry,
      ),
    );
  }

  void _changeGamePlayback(String path, GamePlaybackOverrides value) {
    _pendingGamePlayback[path] = (
      value: value,
      revision: ++_gamePlaybackRevision,
    );
    _gamePlaybackTimer?.cancel();
    _gamePlaybackTimer = Timer(
      const Duration(milliseconds: 200),
      _flushGamePlayback,
    );
  }

  void _flushGamePlayback() {
    _gamePlaybackTimer?.cancel();
    _gamePlaybackTimer = null;
    if (_pendingGamePlayback.isEmpty) return;
    final pending = Map.of(_pendingGamePlayback);
    unawaited(_saveGamePlayback(pending));
  }

  Future<void> _saveGamePlayback(Map<String, _GamePlaybackEdit> pending) async {
    final saved = await _save(
      (current) => current.copyWith(
        games: [
          for (final game in current.games)
            if (pending[game.path] case final updated?)
              game.copyWith(playback: updated.value)
            else
              game,
        ],
      ),
      notifyOnFailure: false,
    );
    if (saved) {
      for (final entry in pending.entries) {
        if (_pendingGamePlayback[entry.key] == entry.value) {
          _pendingGamePlayback.remove(entry.key);
        }
      }
    } else if (mounted && _gamePlaybackTimer == null) {
      final context = _messenger.currentContext;
      if (context == null || !context.mounted) return;
      _notify(
        tr(context, 'Could not save game settings.', '无法保存游戏设置。'),
        action: SnackBarAction(
          label: tr(context, 'Retry', '重试'),
          onPressed: _flushGamePlayback,
        ),
      );
    }
  }

  void _changeSettings({
    bool? dark,
    bool? backgroundEffects,
    String? language,
    GameScaling? scaling,
    GameOutputResolution? outputResolution,
    FrameEnhancementSettings? frameEnhancement,
    bool? touchControls,
    double? keyboardOpacity,
    KiriKiriPluginLoadMode? pluginLoadMode,
  }) {
    final (:appearance, :playback, pluginLoadMode: currentPluginLoadMode) =
        _preferences;
    final next = (
      appearance: (
        dark: dark ?? appearance.dark,
        backgroundEffects: backgroundEffects ?? appearance.backgroundEffects,
        language: language ?? appearance.language,
      ),
      playback: (
        scaling: scaling ?? playback.scaling,
        outputResolution: outputResolution ?? playback.outputResolution,
        frameEnhancement: frameEnhancement ?? playback.frameEnhancement,
        touchControls: touchControls ?? playback.touchControls,
        keyboardOpacity: keyboardOpacity ?? playback.keyboardOpacity,
      ),
      pluginLoadMode: pluginLoadMode ?? currentPluginLoadMode,
    );
    if (next == _preferences) return;
    setState(() => _preferences = next);
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = Timer(
      const Duration(milliseconds: 200),
      _flushSettings,
    );
  }

  void _flushSettings() {
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = null;
    unawaited(_saveSettings());
  }

  void _flushPendingSettings() {
    if (_settingsSaveTimer != null) _flushSettings();
  }

  Future<void> _saveSettings() async {
    late ShellPreferences attempted;
    final saved = await _save((current) {
      attempted = _preferences;
      return attempted == current.preferences
          ? current
          : current.copyWith(preferences: attempted);
    }, notifyOnFailure: false);
    if (!mounted || attempted != _preferences) return;
    setState(() => _settingsSaveFailed = !saved);
    final context = _messenger.currentContext;
    if (!saved &&
        _page != ShellPage.settings &&
        context != null &&
        context.mounted) {
      _notify(
        tr(context, 'Could not save settings.', '无法保存设置。'),
        action: SnackBarAction(
          label: tr(context, 'Retry', '重试'),
          onPressed: _flushSettings,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final (:appearance, :playback, :pluginLoadMode) = _preferences;
    return MaterialApp(
      title: 'Aether Flutter Preview',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messenger,
      navigatorObservers: _acceptsGameImports ? [_libraryNavigator] : const [],
      supportedLocales: const [Locale('en'), Locale('zh')],
      locale: appearance.language.isEmpty ? null : Locale(appearance.language),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: AstryxPalette(appearance.dark).theme(),
      themeAnimationDuration: Duration.zero,
      home: Builder(
        builder: (context) {
          final game = _playing;
          final gamePlayback = game == null
              ? null
              : _pendingGamePlayback[game.path]?.value ??
                    _data.games
                        .where((entry) => entry.path == game.path)
                        .firstOrNull
                        ?.playback ??
                    game.playback;
          return Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: game != null,
                child: TickerMode(
                  enabled: game == null,
                  child: _shell(context, appearance),
                ),
              ),
              if (game != null && dedicatedPlayers.containsKey(game.runtime))
                DedicatedPlayerPage(
                  key: ValueKey(game.path),
                  game: game,
                  diagnostics: _diagnostics,
                  preferences: gamePlayback?.resolve(playback) ?? playback,
                  controlLayout:
                      gamePlayback?.controlLayout ?? GameControlLayout.standard,
                  onStarted: () => unawaited(_recordPlay(game)),
                  savePlayTime: (seconds) => _recordPlayTime(game, seconds),
                  onPlayTimeSaveFailure: _reportPlayTimeFailure,
                  onFinished: _finishGame,
                )
              else if (game != null)
                RuntimePlayerPage(
                  key: ValueKey(game.path),
                  game: game,
                  diagnostics: _diagnostics,
                  preferences: gamePlayback?.resolve(playback) ?? playback,
                  scalingOverride: gamePlayback?.scaling,
                  outputResolutionOverride: gamePlayback?.outputResolution,
                  frameEnhancementOverride: gamePlayback?.frameEnhancement,
                  appFrameEnhancement: playback.frameEnhancement,
                  pluginLoadMode: pluginLoadMode,
                  controlLayout:
                      gamePlayback?.controlLayout ?? GameControlLayout.standard,
                  onStarted: () => unawaited(_recordPlay(game)),
                  savePlayTime: (seconds) => _recordPlayTime(game, seconds),
                  onPlayTimeSaveFailure: _reportPlayTimeFailure,
                  onFinished: _finishGame,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _tabContent(
    BuildContext context,
    ShellPage page,
    Appearance appearance,
    double bottomInset,
  ) => switch (page) {
    ShellPage.settings => SettingsPage(
      active: page == _page && _playing == null,
      detailsOpen: _settingsDetailsOpen,
      onDetailsChanged: _setSettingsDetailsOpen,
      value: appearance,
      changed: _loading || _loadFailed ? null : _changeSettings,
      playback: _preferences.playback,
      pluginLoadMode: _preferences.pluginLoadMode,
      frameEnhancementCapabilities: _frameEnhancementCapabilities,
      loading: _loading,
      retryLoad: _loadFailed ? _retryLoad : null,
      retrySave: _settingsSaveFailed ? _flushSettings : null,
      storage: _settingsStorage,
      appVersion: _appVersion,
      diagnostics: _diagnostics,
      showLibrary: () => _navigate(ShellPage.games),
      runtimeCache: _runtimeCache,
      runCacheOperation: (operation) =>
          unawaited(_runCacheOperation(operation)),
      notify: _notify,
      games: _data.games.length,
      nativeSessions: [..._nativeSessions, ..._availableDedicatedPlayers],
      bottomInset: bottomInset,
    ),
    ShellPage.videos || ShellPage.flash => MediaLibraryPage(
      kind: page == ShellPage.flash
          ? MediaLibraryKind.flash
          : MediaLibraryKind.video,
      bottomInset: bottomInset,
      playback: _preferences.playback,
      active: page == _page && _playing == null,
    ),
    ShellPage.games => LibraryPage(
      games: _data.games,
      bottomInset: bottomInset,
      cards: _pendingCards ?? _data.cards,
      busy: _libraryBusy,
      loading: _loading,
      importing: _importing,
      copyingFromFiles: _copyingGamesFromFiles,
      folderOnlyImport: _folderOnlyImport,
      retryLoad: _loadFailed ? _retryLoad : null,
      importGame: () => unawaited(_import(context)),
      changeDisplay: _changeDisplay,
      play: (game) => _playGame(context, game),
      details: (game) => _showGameDetails(context, game),
      coverRevision: (game) => _coverRevisions[game.path] ?? 0,
      remove: (game) => unawaited(_remove(context, game)),
    ),
  };

  Widget _shell(BuildContext context, Appearance appearance) {
    final palette = AstryxPalette.of(context);
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final landscape =
        Theme.of(context).platform == TargetPlatform.iOS &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    // iPhones report matching side insets even when the camera is on the right.
    const clearEdgeMargin = 18.0;
    final clearLeftEdge =
        landscape &&
        _frontCameraOnRight &&
        MediaQuery.viewPaddingOf(context).left > clearEdgeMargin;
    final showBackdrop = appearance.backgroundEffects && !reduceMotion;
    final shell = Scaffold(
      backgroundColor: palette.surface,
      body: SafeArea(
        left: !clearLeftEdge,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final phone = !landscape && constraints.maxWidth < _phoneWidth;
            final tabImages = _tabImages;
            final glass = phone && tabImages != null;
            final showGlass = glass && !keyboardVisible;
            final hideBottomBar = phone && _settingsDetailActive;
            final bottomInset = showGlass
                ? hideBottomBar
                      ? MediaQuery.paddingOf(context).bottom
                      : IosTabBar.height
                : 0.0;
            final bottomBarDuration = reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 180);
            final tabDuration = reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 240);
            final tabExtent = phone
                ? constraints.maxWidth
                : constraints.maxHeight;
            final tabDistance = (24 / tabExtent).clamp(0.0, 0.05);
            final tabOffset = phone
                ? Offset(tabDistance, 0)
                : Offset(0, tabDistance);
            final pane = ClipRRect(
              key: _paneKey,
              borderRadius: BorderRadius.circular(phone || landscape ? 0 : 28),
              child: ColoredBox(
                color: landscape ? Colors.transparent : palette.surface,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (showBackdrop && !landscape) const AstryxBackdrop(),
                    IndexedStack(
                      index: _page.index,
                      sizing: StackFit.expand,
                      children: [
                        for (final page in ShellPage.values)
                          AnimatedSlide(
                            key: ValueKey(page),
                            offset:
                                tabOffset *
                                (page.index - _page.index).sign.toDouble(),
                            duration: tabDuration,
                            curve: Curves.easeOutCubic,
                            child: AnimatedOpacity(
                              opacity: page == _page ? 1 : .58,
                              duration: tabDuration,
                              curve: Curves.easeOutCubic,
                              child: TickerMode(
                                enabled: page == _page,
                                child: ExcludeFocus(
                                  excluding: page != _page,
                                  child: _visitedPages.contains(page)
                                      ? _tabContent(
                                          context,
                                          page,
                                          appearance,
                                          bottomInset,
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
            if (glass) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  pane,
                  if (showGlass)
                    _glassBottomNav(
                      context,
                      tabImages,
                      hidden: hideBottomBar,
                      duration: bottomBarDuration,
                    ),
                ],
              );
            }
            if (landscape) {
              return SafeArea(
                top: false,
                left: false,
                right: false,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (showBackdrop) const AstryxBackdrop(),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: EdgeInsetsDirectional.fromSTEB(
                            clearLeftEdge ? clearEdgeMargin : 6,
                            8,
                            14,
                            8,
                          ),
                          child: Align(
                            widthFactor: 1,
                            child: _rail(context, palette, landscape: true),
                          ),
                        ),
                        Expanded(child: pane),
                      ],
                    ),
                  ],
                ),
              );
            }
            // UIKit accounts for the bottom safe area when the glass bar is
            // hosted at the window edge. The Flutter layout uses SafeArea.
            return SafeArea(
              top: false,
              left: false,
              right: false,
              child: phone
                  ? Column(
                      children: [
                        Expanded(child: pane),
                        if (!hideBottomBar) _bottomNav(context),
                      ],
                    )
                  : ColoredBox(
                      color: palette.canvas,
                      child: Row(
                        children: [
                          _rail(context, palette),
                          Expanded(child: pane),
                        ],
                      ),
                    ),
            );
          },
        ),
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: shell,
    );
  }

  Widget _rail(
    BuildContext context,
    AstryxPalette palette, {
    bool landscape = false,
  }) => TweenAnimationBuilder<double>(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 240),
    curve: Curves.easeInOutCubic,
    tween: Tween(end: _railExpanded ? (landscape ? 196.0 : 260.0) : 64.0),
    builder: (context, width, _) =>
        _railContents(context, palette, width, landscape),
  );

  Widget _railContents(
    BuildContext context,
    AstryxPalette palette,
    double width,
    bool landscape,
  ) {
    final edgePadding = landscape ? 8.0 : 10.0;
    final gap = landscape ? 6.0 : 8.0;
    final logoSize = landscape ? 36.0 : 40.0;
    final labelOpacity = ((width - 96) / 40).clamp(0.0, 1.0);
    final buttons = ListView(
      shrinkWrap: landscape,
      padding: EdgeInsets.all(edgePadding),
      children: [
        AstryxButton(
          key: const Key('toggle-sidebar'),
          label: _railExpanded
              ? tr(context, 'Collapse sidebar', '收起侧栏')
              : tr(context, 'Expand sidebar', '展开侧栏'),
          height: landscape ? 48 : 56,
          padding: EdgeInsets.symmetric(horizontal: landscape ? 4 : 2),
          onPressed: () => setState(() => _railExpanded = !_railExpanded),
          child: Row(
            children: [
              Image.asset(
                'assets/godot/icons/astryx/${palette.dark ? 'dark/' : ''}icon_80x80.png',
                width: logoSize,
                height: logoSize,
              ),
              if (labelOpacity > 0) ...[
                const SizedBox(width: 14),
                Expanded(
                  child: Opacity(
                    opacity: labelOpacity,
                    child: Text(
                      'Aether',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        for (final page in ShellPage.values) ...[
          SizedBox(height: gap),
          AstryxButton(
            key: Key('nav-${page.name}'),
            label: page.title(context),
            selected: page == _page,
            background: page == _page ? palette.subtle : Colors.transparent,
            padding: EdgeInsets.symmetric(horizontal: landscape ? 12 : 10),
            onPressed: () => _navigate(page),
            child: Row(
              children: [
                AstryxIcon(
                  page.icon,
                  color: page == _page ? palette.ink : palette.secondary,
                ),
                if (labelOpacity > 0) ...[
                  SizedBox(width: landscape ? 14 : 22),
                  Expanded(
                    child: Opacity(
                      opacity: labelOpacity,
                      child: Text(
                        page.title(context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: page == _page
                            ? Theme.of(context).textTheme.titleMedium
                            : Theme.of(context).textTheme.bodyLarge,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
    return SizedBox(
      width: width,
      child: !landscape
          ? buttons
          : Stack(
              children: [
                Positioned.fill(
                  child: _nativeGlassAvailable
                      ? IosGlassSurface(dark: palette.dark)
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: palette.canvas,
                            borderRadius: BorderRadius.circular(22),
                          ),
                        ),
                ),
                buttons,
              ],
            ),
    );
  }

  Widget _glassBottomNav(
    BuildContext context,
    List<Uint8List> images, {
    required bool hidden,
    required Duration duration,
  }) => Positioned(
    left: 0,
    right: 0,
    bottom: 0,
    child: IgnorePointer(
      ignoring: hidden,
      child: ExcludeSemantics(
        excluding: hidden,
        child: AnimatedSlide(
          offset: hidden ? const Offset(0, 1) : Offset.zero,
          duration: duration,
          curve: Curves.easeOutCubic,
          child: IosTabBar(
            labels: [for (final page in ShellPage.values) page.title(context)],
            icons: images.take(ShellPage.values.length).toList(),
            selectedIcons: images.skip(ShellPage.values.length).toList(),
            selectedIndex: _page.index,
            dark: AstryxPalette.of(context).dark,
            deferSelection: false,
            onSelected: (index) async {
              if (_settingsDetailActive) return false;
              _navigate(ShellPage.values[index]);
              return true;
            },
          ),
        ),
      ),
    ),
  );

  Widget _bottomNav(BuildContext context) {
    final palette = AstryxPalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(),
        Padding(
          padding: _flutterTabPadding,
          child: NavigationBar(
            height: _flutterTabHeight,
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 200),
            backgroundColor: palette.surface,
            elevation: 0,
            indicatorColor: Colors.transparent,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
            selectedIndex: _page.index,
            onDestinationSelected: (index) =>
                _navigate(ShellPage.values[index]),
            destinations: [
              for (final page in ShellPage.values)
                NavigationDestination(
                  key: Key('nav-${page.name}'),
                  label: page.title(context),
                  icon: AstryxIcon(page.icon),
                  selectedIcon: AstryxIcon('${page.icon}_selected'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
