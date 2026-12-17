import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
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
    final tempDir = await getTemporaryDirectory();
    final safeName = filename.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File(
      '${tempDir.path}${Platform.pathSeparator}dec_${DateTime.now().millisecondsSinceEpoch}_$safeName',
    );
    await file.writeAsBytes(bytes, flush: true);

    final controller = VideoPlayerController.file(file);
    return DecryptedVideoHandle(
      controller: controller,
      dispose: () async {
        await controller.dispose();
        if (await file.exists()) {
          await file.delete();
        }
      },
    );
  }

  static Future<String> saveDecryptedFile({
    required Uint8List bytes,
    required String filename,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeName = filename.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File(
      '${dir.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_$safeName',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }
}
