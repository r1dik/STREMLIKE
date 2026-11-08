import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_windows/webview_windows.dart';
import 'package:window_manager/window_manager.dart';

import 'anilist.dart' show AniList;

/// Plays YouTube trailers inside the app using Edge WebView2 (built into
/// Windows 10/11). Nothing is loaded until a trailer is actually played.
class TrailerWeb {
  static const _host = 'player.streamplayer.example';
  static Future<bool>? _ready;

  /// True when trailers can play in the app (WebView2 is available).
  static Future<bool> ensureReady() => _ready ??= _init();

  static Future<bool> _init() async {
    if (!Platform.isWindows) return false;
    try {
      if (await WebviewController.getWebViewVersion() == null) return false;
      final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}StreamPlayerTrailers');
      await dir.create(recursive: true);
      await File('${dir.path}${Platform.pathSeparator}player.html').writeAsString(_html);
      await WebviewController.initializeEnvironment(
        userDataPath: '${dir.path}${Platform.pathSeparator}webview-data',
        // Let trailers start by themselves (with sound in the popup).
        additionalArguments: '--autoplay-policy=no-user-gesture-required',
      );
      _folder = dir.path;
      return true;
    } catch (_) {
      return false;
    }
  }

  static String? _folder;

  /// Trailers start at this volume (YouTube's 0-100); full volume is far
  /// louder than most shows.
  static const volume = 20;

  /// A ready controller showing [ytId]. [background]: muted, no controls,
  /// zoomed to fill.
  static Future<WebviewController?> create(String ytId, {bool background = false}) async {
    if (!await ensureReady()) return null;
    final c = WebviewController();
    try {
      await c.initialize();
      await c.setBackgroundColor(Colors.black);
      await c.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await c.addVirtualHostNameMapping(_host, _folder!, WebviewHostResourceAccessKind.allow);
      await c.loadUrl('https://$_host/player.html?v=${Uri.encodeComponent(ytId)}&vol=$volume${background ? '&bg=1' : ''}');
      return c;
    } catch (_) {
      c.dispose();
      return null;
    }
  }

  static Future<void> send(WebviewController c, String command) async {
    try {
      await c.postWebMessage(jsonEncode(command));
    } catch (_) {}
  }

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
var q=new URLSearchParams(location.search), bg=q.get('bg')==='1', v=q.get('v'), player=null;
var vol=parseInt(q.get('vol')||'20',10);
if(bg) document.body.className='bg';
function post(m){try{window.chrome.webview.postMessage(m)}catch(e){}}
var t=document.createElement('script'); t.src='https://www.youtube.com/iframe_api'; document.head.appendChild(t);
function onYouTubeIframeAPIReady(){
  player=new YT.Player('p',{host:'https://www.youtube-nocookie.com',videoId:v,
    playerVars:{autoplay:1,mute:bg?1:0,controls:bg?0:1,rel:0,playsinline:1,iv_load_policy:3,
      disablekb:bg?1:0,fs:bg?0:1,origin:location.origin},
    events:{
      onReady:function(e){e.target.setVolume(vol);if(!bg){e.target.unMute();}e.target.playVideo();post('ready');},
      onStateChange:function(e){if(e.data===1)post('playing');if(e.data===0)post('ended');},
      onError:function(e){post('error:'+e.data);}
    }});
}
if(window.chrome&&window.chrome.webview){window.chrome.webview.addEventListener('message',function(ev){
  var d=ev.data; if(typeof d==='string'&&d.charAt(0)==='"'){try{d=JSON.parse(d)}catch(e){}}
  if(!player||!player.playVideo)return;
  if(d==='pause')player.pauseVideo(); if(d==='play')player.playVideo();
  if(d==='mute')player.mute(); if(d==='unmute'){player.setVolume(vol);player.unMute();}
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
  WebviewController? _c;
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
      _msgs = c.webMessage.listen((m) {
        final s = '$m';
        if (s == 'playing') setState(() => _playing = true);
        if (s.startsWith('error')) setState(() => _problem = true);
      });
      // YouTube's fullscreen button makes the whole window fullscreen.
      _fs = c.containsFullScreenElementChanged.listen((full) {
        try {
          windowManager.setFullScreen(full == true);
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
    try {
      windowManager.setFullScreen(false);
    } catch (_) {}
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
                  : Focus(autofocus: true, child: Webview(_c!)),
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
  const BackgroundTrailer({super.key, required this.ytId});

  @override
  State<BackgroundTrailer> createState() => BackgroundTrailerState();
}

class BackgroundTrailerState extends State<BackgroundTrailer> {
  WebviewController? _c;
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
    final c = await TrailerWeb.create(widget.ytId, background: true);
    if (!mounted) {
      c?.dispose();
      return;
    }
    if (c == null) return;
    _msgs = c.webMessage.listen((m) {
      final s = '$m';
      if (!mounted) return;
      if (s == 'playing') setState(() => _visible = true);
      if (s == 'ended' || s.startsWith('error')) _finish();
    });
    _timeout = Timer(const Duration(seconds: 12), () {
      if (mounted && !_visible) _finish();
    });
    setState(() => _c = c);
  }

  void _finish() {
    setState(() {
      _visible = false;
      _ended = true;
    });
    // Free it once the fade-out is done.
    Timer(const Duration(milliseconds: 800), () {
      _c?.dispose();
      if (mounted) setState(() => _c = null);
    });
  }

  void pause() {
    if (_c != null) TrailerWeb.send(_c!, 'pause');
  }

  void resume() {
    if (_c != null && !_ended) TrailerWeb.send(_c!, 'play');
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
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: const Duration(milliseconds: 700),
        child: Webview(c),
      ),
    );
  }
}
