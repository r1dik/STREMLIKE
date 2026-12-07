import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../settings.dart';
import '../stream_picker.dart';

/// "What's playing" panel: the real video/audio details from the player
/// (updated every second) plus where the stream came from.
Future<void> showStreamInfo(BuildContext context, Player player, StreamItem stream, {VoidCallback? onGarbled}) =>
    showDialog<void>(
      context: context,
      barrierColor: Colors.black26,
      builder: (_) => _StreamInfoDialog(player: player, stream: stream, onGarbled: onGarbled),
    );

class _StreamInfoDialog extends StatefulWidget {
  final Player player;
  final StreamItem stream;
  final VoidCallback? onGarbled;
  const _StreamInfoDialog({required this.player, required this.stream, this.onGarbled});

  @override
  State<_StreamInfoDialog> createState() => _StreamInfoDialogState();
}

class _StreamInfoDialogState extends State<_StreamInfoDialog> {
  static const _props = [
    'video-format', 'video-codec', 'video-params/w', 'video-params/h', 'video-params/pixelformat',
    'video-params/gamma', 'video-params/primaries', 'video-params/colormatrix', 'container-fps',
    'estimated-vf-fps', 'video-bitrate', 'hwdec-current', 'frame-drop-count', 'decoder-frame-drop-count',
    'audio-codec-name', 'audio-codec', 'audio-params/hr-channels', 'audio-params/channel-count',
    'audio-params/samplerate', 'audio-bitrate', 'current-tracks/audio/lang', 'current-tracks/audio/title',
    'current-tracks/sub/lang', 'current-tracks/sub/title', 'current-tracks/sub/codec', 'file-format',
    'file-size', 'demuxer-cache-duration', 'cache-speed',
  ];

  final Map<String, String> _p = {};
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    final platform = widget.player.platform;
    if (platform is! NativePlayer) return;
    for (final k in _props) {
      try {
        _p[k] = (await platform.getProperty(k)).trim();
      } catch (_) {
        _p[k] = '';
      }
    }
    if (mounted) setState(() {});
  }

  String _v(String k) => _p[k] ?? '';
  double? _n(String k) => double.tryParse(_v(k));

  static String _bitrate(double? bps) {
    if (bps == null || bps <= 0) return '';
    return bps >= 1e6 ? '${(bps / 1e6).toStringAsFixed(1)} Mbps' : '${(bps / 1e3).round()} kbps';
  }

  static String _bytes(double? b) {
    if (b == null || b <= 0) return '';
    if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(2)} GB';
    return '${(b / (1 << 20)).toStringAsFixed(0)} MB';
  }

  String _codecName(String short, String long) {
    const names = {
      'hevc': 'HEVC (H.265)', 'h264': 'H.264 (AVC)', 'av1': 'AV1', 'vp9': 'VP9', 'mpeg2video': 'MPEG-2',
      'eac3': 'Dolby Digital Plus (E-AC-3)', 'ac3': 'Dolby Digital (AC-3)', 'truehd': 'Dolby TrueHD',
      'dts': 'DTS', 'aac': 'AAC', 'opus': 'Opus', 'flac': 'FLAC', 'mp3': 'MP3', 'vorbis': 'Vorbis',
      'pcm_s16le': 'PCM', 'pcm_s24le': 'PCM 24-bit',
    };
    final key = short.toLowerCase();
    if (names.containsKey(key)) return names[key]!;
    return short.isNotEmpty ? short.toUpperCase() : long;
  }

  String _resolutionLabel(int h, int w) {
    // Wide movies are shorter than 16:9, so judge by width too.
    if (h >= 2000 || w >= 3600) return '4K';
    if (h >= 1300 || w >= 2400) return '1440p';
    if (h >= 1000 || w >= 1800) return '1080p';
    if (h >= 700 || w >= 1200) return '720p';
    if (h >= 540) return '576p';
    return '${h}p';
  }

  String _dynamicRange(StreamInfo hint) {
    final gamma = _v('video-params/gamma').toLowerCase();
    final dv = hint.dolbyVision;
    if (gamma == 'pq') return dv ? 'Dolby Vision + HDR10' : 'HDR10 (PQ)';
    if (gamma == 'hlg') return 'HLG';
    if (dv) return 'Dolby Vision';
    if (gamma.isEmpty) return '';
    return 'SDR';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.stream;
    final hint = StreamInfo.parse(s);
    final w = _n('video-params/w')?.round() ?? 0;
    final h = _n('video-params/h')?.round() ?? 0;
    final fps = _n('container-fps') ?? _n('estimated-vf-fps');
    final pix = _v('video-params/pixelformat');
    final bitDepth = RegExp(r'p(10|12)').hasMatch(pix) ? '${RegExp(r'p(10|12)').firstMatch(pix)!.group(1)}-bit' : (pix.isEmpty ? '' : '8-bit');
    final hw = _v('hwdec-current');
    final drops = (_n('frame-drop-count') ?? 0) + (_n('decoder-frame-drop-count') ?? 0);
    final channels = _v('audio-params/hr-channels').isNotEmpty
        ? _v('audio-params/hr-channels')
        : (_v('audio-params/channel-count').isEmpty ? '' : '${_v('audio-params/channel-count')} ch');
    final rate = _n('audio-params/samplerate');
    final cached = _n('demuxer-cache-duration');
    final speed = _n('cache-speed');
    final group = releaseGroupOf(s);
    final source = [s.name, s.title, s.description].whereType<String>().where((x) => x.trim().isNotEmpty).join('\n');

    final sections = <String, List<(String, String)>>{
      'Video': [
        ('Resolution', w > 0 ? '$w × $h  (${_resolutionLabel(h, w)})' : ''),
        ('Codec', _codecName(_v('video-format'), _v('video-codec'))),
        ('Dynamic range', _dynamicRange(hint)),
        ('Color', [bitDepth, _v('video-params/primaries')].where((x) => x.isNotEmpty).join(' · ')),
        ('Frame rate', fps == null || fps <= 0 ? '' : '${fps.toStringAsFixed(fps % 1 == 0 ? 0 : 3)} fps'),
        ('Bitrate', _bitrate(_n('video-bitrate'))),
        ('Decoding', hw.isEmpty ? '' : (hw == 'no' ? 'Software (CPU)' : 'Hardware ($hw)')),
        ('Dropped frames', drops > 0 ? drops.toInt().toString() : 'None'),
      ],
      'Audio': [
        ('Codec', _codecName(_v('audio-codec-name'), _v('audio-codec'))),
        ('Channels', channels),
        ('Sample rate', rate == null || rate <= 0 ? '' : '${(rate / 1000).toStringAsFixed(1)} kHz'),
        ('Bitrate', _bitrate(_n('audio-bitrate'))),
        ('Track', [_v('current-tracks/audio/lang').toUpperCase(), _v('current-tracks/audio/title')]
            .where((x) => x.isNotEmpty)
            .join(' · ')),
      ],
      'Subtitles': [
        ('Track', [_v('current-tracks/sub/lang').toUpperCase(), _v('current-tracks/sub/title')]
            .where((x) => x.isNotEmpty)
            .join(' · ')),
        ('Format', _v('current-tracks/sub/codec').toUpperCase()),
      ],
      'Stream': [
        ('Addon', s.addonName),
        ('Release group', group ?? ''),
        ('File', s.filename ?? ''),
        ('Container', _v('file-format').toUpperCase()),
        ('Size', _bytes(_n('file-size')).isNotEmpty ? _bytes(_n('file-size')) : (hint.sizeGb == null ? '' : '${hint.sizeGb!.toStringAsFixed(2)} GB')),
        ('Buffered', cached == null ? '' : '${cached.toStringAsFixed(0)} s ahead'),
        ('Download speed', speed == null || speed <= 0 ? '' : _bitrate(speed * 8)),
      ],
    };

    final theme = Theme.of(context);
    final label = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.keyI): () => Navigator.of(context).pop()},
      child: AlertDialog(
        title: const Row(children: [Icon(Icons.info_outline), SizedBox(width: 10), Text('Stream info')]),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final e in sections.entries)
                if (e.value.any((r) => r.$2.isNotEmpty)) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 4),
                    child: Text(e.key, style: theme.textTheme.titleSmall),
                  ),
                  for (final r in e.value)
                    if (r.$2.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SizedBox(width: 130, child: Text(r.$1, style: label)),
                          Expanded(child: SelectableText(r.$2)),
                        ]),
                      ),
                ],
              if (source.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Text('As listed by the addon', style: theme.textTheme.titleSmall),
                ),
                SelectableText(source, style: theme.textTheme.bodySmall),
              ],
            ]),
          ),
        ),
        actions: [
          if (widget.onGarbled != null)
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onGarbled!();
              },
              child: const Text('Garbled picture: skip this release'),
            ),
          TextButton(
            // Garbled picture with hardware decoding on some TV sticks:
            // switch now, and remember it for this device.
            onPressed: () async {
              final app = context.read<AppState>();
              final soft = app.hardwareDecoding;
              final platform = widget.player.platform;
              if (platform is NativePlayer) {
                await platform.setProperty('hwdec', soft ? 'no' : (Platform.isAndroid ? 'mediacodec-copy' : 'auto-safe'));
              }
              await app.setHardwareDecoding(!soft);
              _read();
            },
            child: Text(context.watch<AppState>().hardwareDecoding ? 'Use software decoding' : 'Use hardware decoding'),
          ),
          TextButton(
            onPressed: () {
              final text = [
                for (final e in sections.entries)
                  for (final r in e.value)
                    if (r.$2.isNotEmpty) '${e.key} ${r.$1}: ${r.$2}',
              ].join('\n');
              Clipboard.setData(ClipboardData(text: text));
            },
            child: const Text('Copy'),
          ),
          FilledButton(autofocus: true, onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
        ],
      ),
    );
  }
}
