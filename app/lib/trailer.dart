import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart' as wf;
import 'package:webview_flutter_android/webview_flutter_android.dart' as wfa;
import 'package:webview_windows/webview_windows.dart';
import 'package:window_manager/window_manager.dart';

import 'anilist.dart' show AniList;
import 'app_log.dart';
import 'settings.dart';

/// A trailer player that's ready to show.
abstract class TrailerHandle {
  Widget view();
  /// 'ready', 'playing', 'ended', 'error:<code>'
  Stream<String> get messages;
  /// 'play', 'pause', 'mute', 'unmute'
  Future<void> send(String command);
  /// Windows: YouTube's fullscreen button was pressed (true) or left (false).
  Stream<bool>? get fullscreenChanges;
  void dispose();
}

class _WindowsTrailer implements TrailerHandle {
  final WebviewController c;
  _WindowsTrailer(this.c);
  @override
  Widget view() => Webview(c);
  @override
  Stream<String> get messages => c.webMessage.map((m) => '$m');
  @override
  Future<void> send(String command) async {
    try {
      await c.postWebMessage(jsonEncode(command));
    } catch (_) {}
  }

  @override
  Stream<bool>? get fullscreenChanges => c.containsFullScreenElementChanged.map((f) => f == true);
  @override
  void dispose() => c.dispose();
}

class _AndroidTrailer implements TrailerHandle {
  final wf.WebViewController c;
  final StreamController<String> _msgs;
  _AndroidTrailer(this.c, this._msgs);
  @override
  Widget view() => wf.WebViewWidget(controller: c);
  @override
  Stream<String> get messages => _msgs.stream;
  @override
  Future<void> send(String command) async {
    try {
      await c.runJavaScript('window.cmd(${jsonEncode(command)})');
    } catch (_) {}
  }

  @override
  Stream<bool>? get fullscreenChanges => null;
  @override
  void dispose() {
    _msgs.close();
    c.loadRequest(Uri.parse('about:blank')).catchError((_) {});
  }
}

/// Plays YouTube trailers inside the app: Edge WebView2 on Windows, the
/// system WebView on Android. Nothing is loaded until a trailer is played.
class TrailerWeb {
  static const _host = 'player.streamplayer.example';
  static Future<bool>? _ready;

  /// True when trailers can play in the app.
  static Future<bool> ensureReady() => _ready ??= _init();

  static Future<bool> _init() async {
    if (Platform.isAndroid) return true;
    if (!Platform.isWindows) return false;
    try {
      if (await WebviewController.getWebViewVersion() == null) {
        AppLog.add('Trailers: WebView2 runtime not installed');
        return false;
      }
    } catch (e) {
      AppLog.add('Trailers: WebView2 check failed: $e');
      return false;
    }
    final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}StreamPlayerTrailers');
    try {
      await dir.create(recursive: true);
      await File('${dir.path}${Platform.pathSeparator}player.html').writeAsString(_html);
    } catch (e) {
      AppLog.add('Trailers: couldn\'t write the player page: $e');
      return false;
    }
    _folder = dir.path;
    // The data folder can be locked by another copy of the app (or left in a
    // bad state), and some Windows builds refuse extra browser options: try a
    // few ways before giving up.
    final local = Platform.environment['LOCALAPPDATA'];
    final folders = [
      if (local != null) '$local${Platform.pathSeparator}StreamPlayer${Platform.pathSeparator}WebView2',
      '${dir.path}${Platform.pathSeparator}webview-data',
      '${dir.path}${Platform.pathSeparator}webview-data-$pid',
    ];
    for (final args in ['--autoplay-policy=no-user-gesture-required', null]) {
      for (final data in folders) {
        try {
          await Directory(data).create(recursive: true);
          await WebviewController.initializeEnvironment(userDataPath: data, additionalArguments: args);
          AppLog.add('Trailers: WebView2 ready ($data${args == null ? ', no extra options' : ''})');
          return true;
        } catch (e) {
          final msg = '$e';
          // Already set up earlier in this run: fine.
          if (msg.toLowerCase().contains('already')) return true;
          AppLog.add('Trailers: WebView2 setup failed ($data${args == null ? ', no extra options' : ''}): $msg');
        }
      }
    }
    return false;
  }

  static String? _folder;

  /// Trailers start at this volume (YouTube's 0-100); full volume is far
  /// louder than most shows.
  static const volume = 20;

  /// A ready player showing [ytId]. [background]: muted, no controls,
  /// zoomed to fill.
  static Future<TrailerHandle?> create(String ytId, {bool background = false}) async {
    if (!await ensureReady()) return null;
    final query = '?v=${Uri.encodeComponent(ytId)}&vol=$volume${background ? '&bg=1' : ''}';
    if (Platform.isAndroid) {
      final msgs = StreamController<String>.broadcast();
      final c = wf.WebViewController();
      try {
        await c.setJavaScriptMode(wf.JavaScriptMode.unrestricted);
        await c.setBackgroundColor(Colors.black);
        await c.addJavaScriptChannel('Host', onMessageReceived: (m) {
          if (!msgs.isClosed) msgs.add(m.message);
        });
        final platform = c.platform;
        if (platform is wfa.AndroidWebViewController) {
          await platform.setMediaPlaybackRequiresUserGesture(false);
        }
        // No YouTube fullscreen button inside the app on Android.
        final html = _html.replaceFirst('<script>', '<script>window.__q=${jsonEncode('$query&fs=0')};');
        await c.loadHtmlString(html, baseUrl: 'https://www.youtube.com');
        return _AndroidTrailer(c, msgs);
      } catch (_) {
        await msgs.close();
        return null;
      }
    }
    final c = WebviewController();
    try {
      await c.initialize();
      await c.setBackgroundColor(Colors.black);
      await c.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await c.addVirtualHostNameMapping(_host, _folder!, WebviewHostResourceAccessKind.allow);
      await c.loadUrl('https://$_host/player.html$query');
      return _WindowsTrailer(c);
    } catch (e) {
      AppLog.add('Trailers: player didn\'t start: $e');
      c.dispose();
      return null;
    }
  }

  static Future<void> send(TrailerHandle c, String command) => c.send(command);

  // A tiny page hosting YouTube's player. It reports back 'playing',
  // 'ended' and 'error:<code>' and accepts 'play', 'pause', 'mute', 'unmute'.
  static const _html = r'''<!doctype html>
<html><head><meta charset="utf-8">
<meta name="referrer" content="strict-origin-when-cross-origin">
<style>
html,body{margin:0;height:100%;background:#000;overflow:hidden}
#p{position:absolute;left:0;top:0;width:100%;height:100%;border:0}
body.bg #p{width:100vw;height:56.25vw;min-height:100vh;min-width:177.78vh;left:50%;top:50%;transform:translate(-50%,-50%)}
</style></head>
<body><div id="p"></div>
<script>
var q=new URLSearchParams(window.__q||location.search), bg=q.get('bg')==='1', v=q.get('v'), player=null, nofs=q.get('fs')==='0';
var vol=parseInt(q.get('vol')||'20',10);
if(bg) document.body.className='bg';
function post(m){try{if(window.Host){Host.postMessage(m)}else{window.chrome.webview.postMessage(m)}}catch(e){}}
var t=document.createElement('script'); t.src='https://www.youtube.com/iframe_api'; document.head.appendChild(t);
function onYouTubeIframeAPIReady(){
  player=new YT.Player('p',{host:'https://www.youtube-nocookie.com',videoId:v,
    playerVars:{autoplay:1,mute:bg?1:0,controls:bg?0:1,rel:0,playsinline:1,iv_load_policy:3,
      disablekb:bg?1:0,fs:(bg||nofs)?0:1,origin:location.origin},
    events:{
      onReady:function(e){e.target.setVolume(vol);if(!bg){e.target.unMute();}e.target.playVideo();post('ready');},
      onStateChange:function(e){if(e.data===1)post('playing');if(e.data===0)post('ended');},
      onError:function(e){post('error:'+e.data);}
    }});
}
window.cmd=function(d){
  if(!player||!player.playVideo)return;
  if(d==='pause')player.pauseVideo(); if(d==='play')player.playVideo();
  if(d==='mute')player.mute(); if(d==='unmute'){player.setVolume(vol);player.unMute();}
};
if(window.chrome&&window.chrome.webview){window.chrome.webview.addEventListener('message',function(ev){
  var d=ev.data; if(typeof d==='string'&&d.charAt(0)==='"'){try{d=JSON.parse(d)}catch(e){}}
  window.cmd(d);
});}
</script></body></html>''';
}

String youtubeUrl(String ytId) => 'https://www.youtube.com/watch?v=$ytId';

/// Trailer button: popup player over the page (or YouTube in the browser
/// when WebView2 isn't available).
Future<void> showTrailer(BuildContext context, String ytId, String title) async {
  if (!await TrailerWeb.ensureReady()) {
    await AniList.openInBrowser(youtubeUrl(ytId));
    return;
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black87,
    builder: (_) => _TrailerDialog(ytId: ytId, title: title),
  );
}

class _TrailerDialog extends StatefulWidget {
  final String ytId;
  final String title;
  const _TrailerDialog({required this.ytId, required this.title});

  @override
  State<_TrailerDialog> createState() => _TrailerDialogState();
}

class _TrailerDialogState extends State<_TrailerDialog> {
  TrailerHandle? _c;
  StreamSubscription? _msgs, _fs;
  bool _playing = false;
  bool _problem = false;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    TrailerWeb.create(widget.ytId).then((c) {
      if (!mounted) {
        c?.dispose();
        return;
      }
      if (c == null) {
        setState(() => _problem = true);
        return;
      }
      _msgs = c.messages.listen((s) {
        if (!mounted) return;
        if (s == 'playing') setState(() => _playing = true);
        if (s.startsWith('error')) setState(() => _problem = true);
      });
      // YouTube's fullscreen button makes the whole window fullscreen.
      _fs = c.fullscreenChanges?.listen((full) {
        try {
          windowManager.setFullScreen(full);
        } catch (_) {}
      });
      _timeout = Timer(const Duration(seconds: 12), () {
        if (mounted && !_playing) setState(() => _problem = true);
      });
      setState(() => _c = c);
    });
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _msgs?.cancel();
    _fs?.cancel();
    _c?.dispose();
    if (Platform.isWindows) {
      try {
        windowManager.setFullScreen(false);
      } catch (_) {}
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final w = (size.width * 0.8).clamp(480.0, 1400.0);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).pop()},
      child: Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: w,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              color: const Color(0xFF16141C),
              padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
              child: Row(children: [
                Expanded(
                  child: Text('${widget.title} · Trailer',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                ),
                if (_problem)
                  TextButton.icon(
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('Open on YouTube'),
                    onPressed: () => AniList.openInBrowser(youtubeUrl(widget.ytId)),
                  ),
                IconButton(
                  tooltip: 'Close (Esc)',
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ]),
            ),
            AspectRatio(
              aspectRatio: 16 / 9,
              child: _c == null
                  ? Center(
                      child: _problem
                          ? const Text('This trailer can\'t play here.',
                              style: TextStyle(color: Colors.white70))
                          : const CircularProgressIndicator())
                  : Focus(autofocus: true, child: _c!.view()),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Netflix-style muted trailer behind a title page's header. Fades in once
/// it's actually playing and fades back to the artwork when it ends.
class BackgroundTrailer extends StatefulWidget {
  final String ytId;
  /// Called when what the trailer can do changes (e.g. no sound to unmute).
  final VoidCallback? onChanged;
  const BackgroundTrailer({super.key, required this.ytId, this.onChanged});

  @override
  State<BackgroundTrailer> createState() => BackgroundTrailerState();
}

class BackgroundTrailerState extends State<BackgroundTrailer> {
  TrailerHandle? _c;
  // Or played by the app's own video player, from a link the server gets.
  Player? _p;
  VideoController? _vc;
  final _subs = <StreamSubscription>[];

  /// The app's own player plays the picture only (no sound to unmute).
  bool get canUnmute => _p == null;
  StreamSubscription? _msgs;
  Timer? _start, _timeout;
  bool _visible = false;
  bool muted = true;
  bool _ended = false;

  bool get active => _visible && !_ended;

  @override
  void initState() {
    super.initState();
    // Wait a moment so flicking through pages doesn't start lots of videos.
    _start = Timer(const Duration(milliseconds: 1500), _load);
  }

  Future<void> _load() async {
    if (await _loadNative()) return;
    final c = await TrailerWeb.create(widget.ytId, background: true);
    if (!mounted) {
      c?.dispose();
      return;
    }
    if (c == null) return;
    _msgs = c.messages.listen((s) {
      if (!mounted) return;
      if (s == 'playing') setState(() => _visible = true);
      if (s.startsWith('error')) AppLog.add('Trailers: YouTube error ${s.substring(6)} for ${widget.ytId}');
      if (s == 'ended' || s.startsWith('error')) _finish();
    });
    // Slow connections: give YouTube a while before giving up.
    _timeout = Timer(const Duration(seconds: 25), () {
      if (mounted && !_visible) _finish();
    });
    setState(() => _c = c);
  }

  /// The lighter way: the server turns the YouTube id into a direct video
  /// link and the app's own player shows it (muted, 720p at most). False when
  /// the server can't, so the YouTube web player is used instead.
  Future<bool> _loadNative() async {
    final app = context.read<AppState>();
    final t = app.tracker;
    if (t == null || !app.trackerFeatures.contains('trailers')) return false;
    Map<String, dynamic> link;
    try {
      link = await t.trailerLink(widget.ytId);
    } catch (e) {
      AppLog.add('Trailers: server couldn\'t get ${widget.ytId}: $e');
      return false;
    }
    if (!mounted) return true;
    final url = link['url'] as String?;
    if (url == null) return false;
    final headers = {
      for (final e in ((link['headers'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
    };
    final p = Player(configuration: const PlayerConfiguration(muted: true, title: 'Trailer'));
    final vc = VideoController(p, configuration: const VideoControllerConfiguration(width: 1280, height: 720));
    _p = p;
    _vc = vc;
    _subs.add(p.stream.completed.listen((done) {
      if (done && mounted) _finish();
    }));
    _subs.add(p.stream.error.listen((e) {
      AppLog.add('Trailers: player error for ${widget.ytId}: $e');
      if (mounted && !_visible) _finish();
    }));
    vc.waitUntilFirstFrameRendered.then((_) {
      if (mounted && !_ended) setState(() => _visible = true);
    });
    _timeout = Timer(const Duration(seconds: 25), () {
      if (mounted && !_visible) _finish();
    });
    AppLog.add('Trailers: opening ${widget.ytId} behind the page');
    await p.setVolume(0);
    await p.open(Media(url, httpHeaders: headers));
    if (mounted) setState(() {});
    widget.onChanged?.call();
    return true;
  }

  void _finish() {
    setState(() {
      _visible = false;
      _ended = true;
    });
    // Free it once the fade-out is done.
    Timer(const Duration(milliseconds: 800), () {
      _c?.dispose();
      _p?.dispose();
      if (mounted) {
        setState(() {
          _c = null;
          _p = null;
          _vc = null;
        });
      }
    });
  }

  void pause() {
    _p?.pause();
    if (_c != null) TrailerWeb.send(_c!, 'pause');
  }

  void resume() {
    if (_ended) return;
    _p?.play();
    if (_c != null) TrailerWeb.send(_c!, 'play');
  }

  void toggleMute() {
    if (_c == null) return;
    muted = !muted;
    TrailerWeb.send(_c!, muted ? 'mute' : 'unmute');
    setState(() {});
  }

  @override
  void dispose() {
    _start?.cancel();
    _timeout?.cancel();
    _msgs?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _c?.dispose();
    _p?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c, vc = _vc;
    if (c == null && vc == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: const Duration(milliseconds: 700),
        child: vc != null
            ? Video(controller: vc, controls: NoVideoControls, fit: BoxFit.cover, fill: Colors.transparent)
            : c!.view(),
      ),
    );
  }
}
