import 'dart:js_interop';
import 'dart:typed_data';

import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

class DecryptedVideoHandle {
  const DecryptedVideoHandle({
    required this.controller,
    required this.dispose,
  });

  final VideoPlayerController controller;
  final Future<void> Function() dispose;
}

class MediaPlatformHelper {
  MediaPlatformHelper._();

  static Future<DecryptedVideoHandle> createVideoController({
    required Uint8List bytes,
    required String filename,
  }) async {
    final mime = _guessVideoMime(filename);
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: mime),
    );
    final objectUrl = web.URL.createObjectURL(blob);
    final controller = VideoPlayerController.networkUrl(Uri.parse(objectUrl));

    return DecryptedVideoHandle(
      controller: controller,
      dispose: () async {
        await controller.dispose();
        web.URL.revokeObjectURL(objectUrl);
      },
    );
  }

  static Future<String> saveDecryptedFile({
    required Uint8List bytes,
    required String filename,
  }) async {
    final safeName = filename
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"|?*]'), '_')
        .replaceAll(RegExp(r'\.{2,}'), '.')
        .trim();
    final downloadName =
        (safeName.isEmpty || safeName == '.' || safeName == '..')
            ? 'attachment.bin'
            : safeName;
    final blob = web.Blob([bytes.toJS].toJS);
    final url = web.URL.createObjectURL(blob);
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement
      ..href = url
      ..download = downloadName;
    anchor.click();
    web.URL.revokeObjectURL(url);
    return 'Downloaded $downloadName';
  }

  static String _guessVideoMime(String filename) {
    final lower = filename.toLowerCase();
    if (lower.endsWith('.webm')) return 'video/webm';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    return 'video/mp4';
  }
}
