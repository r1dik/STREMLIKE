import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'theme.dart';

import 'app_log.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'screens/calendar_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/browse_screen.dart';
import 'screens/home_screen.dart';
import 'screens/library_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'desktop.dart';
import 'device.dart';
import 'nav.dart';
import 'new_episodes.dart';
import 'profiles.dart';
import 'pairing.dart';
import 'party.dart';
import 'remote.dart';
import 'settings.dart';
import 'updater.dart';
import 'widgets/people_settings.dart';
import 'widgets/update_dialog.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  AppLog.install();
  // Keep more decoded posters around on PCs (plenty of memory), so scrolling
  // back through rows doesn't decode them again.
  if (Platform.isWindows) PaintingBinding.instance.imageCache.maximumSizeBytes = 300 << 20;
  // Show what went wrong instead of a blank gray box, so it can be reported.
  ErrorWidget.builder = (details) => Material(
        color: const Color(0xFF1E1B24),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: SelectableText(
              'Something went wrong on this screen. Please send this to get it fixed:\n\n'
              '${details.exceptionAsString()}\n\n${details.stack?.toString().split('\n').take(8).join('\n') ?? ''}',
              style: const TextStyle(color: Color(0xFFFFB4AB), fontSize: 13),
            ),
          ),
        ),
      );
  MediaKit.ensureInitialized();
  await Device.init();
  AppLog.openFile(Device.supportDir);
  await Desktop.instance.init(args);
  final state = AppState();
  await state.load();
  runApp(ChangeNotifierProvider.value(value: state, child: const StreamPlayerApp()));
}

/// Lets notifications open pages from outside the widget tree.
final navigatorKey = GlobalKey<NavigatorState>();

class StreamPlayerApp extends StatelessWidget {
  const StreamPlayerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Stream Player',
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      navigatorObservers: [routeObserver],
      // Let rows be dragged with the mouse, not just touch/trackpad.
      scrollBehavior: const MaterialScrollBehavior().copyWith(
        dragDevices: {PointerDeviceKind.touch, PointerDeviceKind.mouse, PointerDeviceKind.trackpad, PointerDeviceKind.stylus},
      ),
      themeMode: ThemeMode.dark,
      darkTheme: buildTheme(),
      // Esc and the mouse's back button go back a page.
      builder: (context, child) => Listener(
        onPointerDown: (e) {
          if (e.buttons & kBackMouseButton != 0) navigatorKey.currentState?.maybePop();
        },
        child: Shortcuts(
          // TV remotes: the OK / centre button works like Enter.
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
          },
          child: CallbackShortcuts(
            bindings: {
              // Back a page; on the first page, leave full screen.
              const SingleActivator(LogicalKeyboardKey.escape): () {
                final nav = navigatorKey.currentState;
                if (nav != null && nav.canPop()) {
                  nav.maybePop();
                } else if (Desktop.instance.fullScreen.value) {
                  Desktop.instance.setAppFullScreen(false);
                }
              },
              // Cinema mode: the whole app full screen (Windows).
              const SingleActivator(LogicalKeyboardKey.f11): () =>
                  Desktop.instance.toggleAppFullScreen(),
              const SingleActivator(LogicalKeyboardKey.goBack): () =>
                  navigatorKey.currentState?.maybePop(),
              // Restart the app (Windows).
              const SingleActivator(LogicalKeyboardKey.keyR, control: true, shift: true): () =>
                  Desktop.instance.restart(),
            },
            child: child!,
          ),
        ),
      ),
      home: const Shell(),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;
  NewEpisodeNotifier? _notifier;
  bool _askingLock = false;
  RemoteReceiver? _remote;
  // TV remote: the side menu and the page are separate focus areas.
  final _railScope = FocusScopeNode(debugLabel: 'rail');
  final _bodyScope = FocusScopeNode(debugLabel: 'page');

  /// Left on the page with nothing further left: go to the side menu, on the
  /// tab you're in.
  KeyEventResult _bodyKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.arrowLeft) return KeyEventResult.ignored;
    final focused = FocusManager.instance.primaryFocus;
    if (focused != null && focused.focusInDirection(TraversalDirection.left)) return KeyEventResult.handled;
    final items = _railScope.traversalDescendants.where((n) => n.canRequestFocus).toList()
      ..sort((a, b) => a.rect.top.compareTo(b.rect.top));
    if (items.isEmpty) return KeyEventResult.ignored;
    // The destinations are the last seven (the profile button comes first).
    final i = items.length - 7 + _index;
    (i >= 0 && i < items.length ? items[i] : items.last).requestFocus();
    return KeyEventResult.handled;
  }

  bool _askingExit = false;

  /// Back on the main screen: make sure before leaving the app.
  Future<void> _confirmExit() async {
    if (_askingExit) return;
    _askingExit = true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Exit Stream Player?'),
        actions: [
          TextButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Exit')),
        ],
      ),
    );
    _askingExit = false;
    if (leave == true) await SystemNavigator.pop();
  }

  /// Right from the side menu: back to where you were on the page.
  KeyEventResult _railKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
    _bodyScope.requestFocus();
    if (_bodyScope.focusedChild == null) _bodyScope.nextFocus();
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _railScope.dispose();
    _bodyScope.dispose();
    _notifier?.dispose();
    _remote?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _index = app.isConfigured ? app.lastTab.clamp(0, 6) : 6;
    _notifier = NewEpisodeNotifier(app, navigatorKey)..start();
    _remote = RemoteReceiver(app, navigatorKey)..start();
    // A new TV: offer the phone setup straight away.
    if (Device.isTv && app.tracker == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showReceivePairing(context);
      });
    }
    if (Updater.supported && app.autoCheckUpdates) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkForUpdate(app));
    }
    // Locked profile (PIN set on another device): pick or unlock first.
    void checkLock() {
      if (app.lockedOut && !_askingLock && mounted) {
        _askingLock = true;
        showWhoIsWatching(context).whenComplete(() => _askingLock = false);
      }
    }
    app.addListener(checkLock);
    // Another part of the app (voice, a phone) asked for a tab.
    shellTab.addListener(() {
      final t = shellTab.value;
      if (t != null && mounted) {
        navigatorKey.currentState?.popUntil((r) => r.isFirst);
        setState(() => _index = t);
        shellTab.value = null;
      }
    });
    if (app.homeProfiles.length > 1 && app.askWhoOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showWhoIsWatching(context);
      });
    }
  }

  Widget _profileButton(AppState app, {bool compact = false}) {
    final p = app.activeProfile;
    if (p == null) return const SizedBox(height: 8);
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: PopupMenuButton<Object>(
        tooltip: 'Watching as ${p.name}',
        onSelected: (v) {
          if (v is Profile) {
            switchToProfile(context, v);
          } else if (v == 'party') {
            showJoinParty(context);
          } else if (v == 'lead') {
            startPartyLobby(context);
          } else if (v == 'manage') {
            setState(() => _index = 6);
          }
        },
        itemBuilder: (_) => [
          for (final o in app.homeProfiles)
            PopupMenuItem<Object>(
              value: o,
              enabled: o.id != p.id,
              child: Row(children: [
                CircleAvatar(radius: 12, child: Text(o.initial, style: const TextStyle(fontSize: 12))),
                const SizedBox(width: 10),
                Text(o.name),
                if (o.id == p.id) ...[const SizedBox(width: 8), const Icon(Icons.check, size: 16)],
              ]),
            ),
          const PopupMenuDivider(),
          const PopupMenuItem<Object>(value: 'lead', child: Text('Start watch together…')),
          const PopupMenuItem<Object>(value: 'party', child: Text('Join watch together…')),
          const PopupMenuItem<Object>(value: 'manage', child: Text('Manage profiles…')),
        ],
        child: compact
            ? CircleAvatar(radius: 16, child: Text(p.initial, style: const TextStyle(fontSize: 13)))
            : Column(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(radius: 18, child: Text(p.initial)),
          const SizedBox(height: 4),
          SizedBox(
            width: 72,
            child: Text(p.name,
                textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
          ),
        ]),
      ),
    );
  }

  Future<void> _checkForUpdate(AppState app) async {
    final last = await Updater.takeLastResult();
    if (last != null && mounted) {
      if (last.contains('failed')) {
        await showDialog<void>(
          context: context,
          builder: (dctx) => AlertDialog(
            title: const Text('The last update didn\'t install'),
            content: SelectableText(last),
            actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('OK'))],
          ),
        );
      } else if (last.contains('installed')) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Updated to build $kBuildNumber')));
      }
    }
    final updater = Updater.forApp(app);
    try {
      final info = await updater.check();
      if (info != null && mounted) await showUpdateDialog(context, updater, info);
    } catch (_) {
      // Quiet on startup; Settings > Updates shows the reason.
    }
  }

  bool _askingSync = false;

  /// First time this device connects to a server that already has settings.
  Future<void> _askAboutSync(AppState app) async {
    _askingSync = true;
    final useServer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        title: const Text('Settings found on your server'),
        content: const Text(
            'Another device has saved its addons and settings to your tracker. '
            'Use those here, or keep this device\'s settings and send them to the server?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep this device\'s')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Use server settings')),
        ],
      ),
    );
    if (useServer == true) {
      await app.applyRemoteSettings(app.pendingRemoteSettings!);
      await app.pushSettings(force: true);
    } else {
      await app.keepLocalSettings();
    }
    _askingSync = false;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (app.pendingRemoteSettings != null && !_askingSync) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && app.pendingRemoteSettings != null && !_askingSync) _askAboutSync(app);
      });
    }
    final pages = const [HomeScreen(), BrowseScreen(), SearchScreen(), LibraryScreen(), CalendarScreen(), DownloadsScreen(), SettingsScreen()];
    void select(int i) {
      setState(() => _index = i);
      context.read<AppState>().saveLastTab(i);
    }

    final body = Column(children: [
      // Leading a watch-together session: who's here, and ending it.
      const PartyBanner(),
      Expanded(
        child: IndexedStack(index: _index, children: [
          // Arrow keys only move between things on the page you can see.
          for (var i = 0; i < pages.length; i++) ExcludeFocus(excluding: i != _index, child: pages[i]),
        ]),
      ),
    ]);

    if (Device.touch) {
      // Phone: tabs along the bottom, profile button in the corner.
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          _index == 0 ? _confirmExit() : select(0);
        },
        child: Scaffold(
          body: SafeArea(
            bottom: false,
            child: Stack(children: [
              body,
              if (app.activeProfile != null && app.homeProfiles.length > 1 && _index == 0)
                Positioned(top: 4, right: 4, child: _profileButton(app, compact: true)),
            ]),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: select,
            labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
            height: 64,
            destinations: const [
              NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
              NavigationDestination(icon: Icon(Icons.explore_outlined), selectedIcon: Icon(Icons.explore), label: 'Browse'),
              NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
              NavigationDestination(icon: Icon(Icons.video_library_outlined), selectedIcon: Icon(Icons.video_library), label: 'Library'),
              NavigationDestination(icon: Icon(Icons.calendar_month_outlined), selectedIcon: Icon(Icons.calendar_month), label: 'Calendar'),
              NavigationDestination(icon: Icon(Icons.download_outlined), selectedIcon: Icon(Icons.download), label: 'Downloads'),
              NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
            ],
          ),
        ),
      );
    }

    return PopScope(
      // Android TV / Fire TV: Back on the main screen asks before leaving.
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
      body: Row(
        children: [
          FocusScope(
            node: _railScope,
            onKeyEvent: _railKey,
            child: NavigationRail(
            selectedIndex: _index,
            onDestinationSelected: select,
            labelType: NavigationRailLabelType.all,
            scrollable: true, // a small window or a TV with large text
            leading: _profileButton(app),
            destinations: const [
              NavigationRailDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: Text('Home')),
              NavigationRailDestination(icon: Icon(Icons.explore_outlined), selectedIcon: Icon(Icons.explore), label: Text('Browse')),
              NavigationRailDestination(icon: Icon(Icons.search), label: Text('Search')),
              NavigationRailDestination(icon: Icon(Icons.video_library_outlined), selectedIcon: Icon(Icons.video_library), label: Text('Library')),
              NavigationRailDestination(icon: Icon(Icons.calendar_month_outlined), selectedIcon: Icon(Icons.calendar_month), label: Text('Calendar')),
              NavigationRailDestination(icon: Icon(Icons.download_outlined), selectedIcon: Icon(Icons.download), label: Text('Downloads')),
              NavigationRailDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: Text('Settings')),
            ],
            // Cinema mode: the whole app full screen (also F11), bottom left.
            trailingAtBottom: true,
            trailing: Desktop.supported && !Device.isTv
                ? ValueListenableBuilder<bool>(
                    valueListenable: Desktop.instance.fullScreen,
                    builder: (context, full, _) => Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: IconButton(
                        tooltip: full ? 'Leave full screen (F11)' : 'Full screen (F11)',
                        icon: Icon(full ? Icons.fullscreen_exit : Icons.fullscreen),
                        onPressed: Desktop.instance.toggleAppFullScreen,
                      ),
                    ),
                  )
                : null,
          ),
          ),
          const VerticalDivider(width: 1),
          // On a TV, start with something selected so the remote works at once.
          Expanded(
              child: Device.isTv
                  ? FocusScope(node: _bodyScope, autofocus: true, onKeyEvent: _bodyKey, child: body)
                  : body),
        ],
      ),
      ),
    );
  }
}
