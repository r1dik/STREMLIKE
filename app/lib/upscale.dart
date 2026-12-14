import 'dart:io';

import 'models.dart';

/// Anime4K upscaling (Windows): mpv shaders that sharpen and upscale anime
/// line art on the graphics card. The shader files ship with the Windows app
/// in `shaders/anime4k` (MIT licence, see LICENSE there).
class Upscale {
  /// Only the Windows app ships the shaders.
  static bool get supported => Platform.isWindows;

  /// Anime4K's "HQ" presets (from Anime4K's own mpv setup guide).
  static const presets = <String, List<String>>{
    // Mode A: most 1080p and 720p anime.
    'A': [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_VL.glsl',
      'Anime4K_Upscale_CNN_x2_VL.glsl',
      'Anime4K_AutoDownscalePre_x2.glsl',
      'Anime4K_AutoDownscalePre_x4.glsl',
      'Anime4K_Upscale_CNN_x2_M.glsl',
    ],
    // Mode B: softer, for anime that looks over-sharpened with A.
    'B': [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_Soft_VL.glsl',
      'Anime4K_Upscale_CNN_x2_VL.glsl',
      'Anime4K_AutoDownscalePre_x2.glsl',
      'Anime4K_AutoDownscalePre_x4.glsl',
      'Anime4K_Upscale_CNN_x2_M.glsl',
    ],
    // Mode C: cleans up low-resolution or noisy video (older anime, DVDs).
    'C': [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Upscale_Denoise_CNN_x2_VL.glsl',
      'Anime4K_AutoDownscalePre_x2.glsl',
      'Anime4K_AutoDownscalePre_x4.glsl',
      'Anime4K_Upscale_CNN_x2_M.glsl',
    ],
  };

  static const presetNames = {
    'A': 'A: most anime',
    'B': 'B: softer',
    'C': 'C: older or low-res',
  };

  static String get _dir {
    final exe = File(Platform.resolvedExecutable).parent.path;
    return '$exe${Platform.pathSeparator}shaders${Platform.pathSeparator}anime4k';
  }

  /// The value for mpv's glsl-shaders option, or null when the files are
  /// missing (an older install, or not Windows).
  static String? shaderList(String mode) {
    if (!supported) return null;
    final files = presets[mode] ?? presets['A']!;
    final paths = [for (final f in files) '$_dir${Platform.pathSeparator}$f'];
    if (!paths.every((p) => File(p).existsSync())) return null;
    // glsl-shaders is a path list: ';' between files on Windows.
    return paths.join(';');
  }

  /// Anime or animation: an anime id (kitsu, mal, anilist) or the genre.
  static bool looksAnime(String metaId, MetaDetail? meta) {
    if (metaId.startsWith('kitsu:') || metaId.startsWith('mal:') || metaId.startsWith('anilist:')) return true;
    return meta?.genres.any((g) => const {'anime', 'animation'}.contains(g.toLowerCase())) ?? false;
  }
}
