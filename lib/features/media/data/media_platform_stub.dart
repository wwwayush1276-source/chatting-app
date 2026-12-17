import 'dart:typed_data';

import 'package:video_player/video_player.dart';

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
    throw UnsupportedError('Video playback unsupported on this platform.');
  }

  static Future<String> saveDecryptedFile({
    required Uint8List bytes,
    required String filename,
  }) async {
    throw UnsupportedError('Saving files unsupported on this platform.');
  }
}
