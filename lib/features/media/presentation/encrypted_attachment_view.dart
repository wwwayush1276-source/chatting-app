import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../chat/domain/decrypted_message.dart';
import '../data/encrypted_media_repository.dart';
import '../data/media_platform_helper.dart';

class EncryptedAttachmentView extends StatefulWidget {
  const EncryptedAttachmentView({
    super.key,
    required this.attachment,
    required this.mediaRepository,
    required this.foregroundColor,
    this.conversationId,
  });

  final ChatAttachment attachment;
  final EncryptedMediaRepository mediaRepository;
  final Color foregroundColor;
  final String? conversationId;

  @override
  State<EncryptedAttachmentView> createState() =>
      _EncryptedAttachmentViewState();
}

class _EncryptedAttachmentViewState extends State<EncryptedAttachmentView> {
  Future<Uint8List>? _imageFuture;

  @override
  void initState() {
    super.initState();
    if (widget.attachment.kind == AttachmentKind.image) {
      _imageFuture = widget.mediaRepository.downloadAndDecrypt(
        widget.attachment,
        expectedConversationId: widget.conversationId,
      );
    }
  }

  @override
  void didUpdateWidget(covariant EncryptedAttachmentView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.storagePath != widget.attachment.storagePath &&
        widget.attachment.kind == AttachmentKind.image) {
      _imageFuture = widget.mediaRepository.downloadAndDecrypt(
        widget.attachment,
        expectedConversationId: widget.conversationId,
      );
    }
  }

  Future<void> _openImageLightbox(Uint8List bytes) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return Dialog.fullscreen(
          child: Scaffold(
            appBar: AppBar(
              title: Text(widget.attachment.fileName),
              actions: [
                IconButton(
                  tooltip: 'Save decrypted file',
                  onPressed: () async {
                    final msg = await MediaPlatformHelper.saveDecryptedFile(
                      bytes: bytes,
                      filename: widget.attachment.fileName,
                    );
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        SnackBar(content: Text('Saved: $msg')),
                      );
                    }
                  },
                  icon: const Icon(Icons.download),
                ),
              ],
            ),
            body: Center(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 4,
                child: Image.memory(bytes),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openVideoPlayer() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _EncryptedVideoDialog(
        attachment: widget.attachment,
        mediaRepository: widget.mediaRepository,
        conversationId: widget.conversationId,
      ),
    );
  }

  Future<void> _openDocumentPreview() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _EncryptedDocumentDialog(
        attachment: widget.attachment,
        mediaRepository: widget.mediaRepository,
        conversationId: widget.conversationId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final att = widget.attachment;
    switch (att.kind) {
      case AttachmentKind.image:
        return FutureBuilder<Uint8List>(
          future: _imageFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return Container(
                width: 220,
                height: 160,
                decoration: BoxDecoration(
                  color: widget.foregroundColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Center(child: CircularProgressIndicator()),
              );
            }
            if (snapshot.hasError || !snapshot.hasData) {
              return Container(
                width: 220,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: widget.foregroundColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Failed to decrypt image: ${snapshot.error ?? 'unknown error'}',
                  style: TextStyle(color: widget.foregroundColor, fontSize: 12),
                ),
              );
            }
            final bytes = snapshot.data!;
            return GestureDetector(
              onTap: () => _openImageLightbox(bytes),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 260,
                    maxHeight: 240,
                  ),
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('Unsupported image encoding'),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      case AttachmentKind.video:
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _openVideoPlayer,
          child: Container(
            width: 240,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: widget.foregroundColor.withValues(alpha: 0.09),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.play_circle_fill,
                  size: 36,
                  color: widget.foregroundColor,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        att.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.foregroundColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'Video • ${EncryptedMediaRepository.formatSize(att.sizeBytes)}',
                        style: TextStyle(
                          color: widget.foregroundColor.withValues(alpha: 0.75),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      case AttachmentKind.document:
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _openDocumentPreview,
          child: Container(
            width: 240,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: widget.foregroundColor.withValues(alpha: 0.09),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.description_outlined,
                  size: 32,
                  color: widget.foregroundColor,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        att.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.foregroundColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'Document • ${EncryptedMediaRepository.formatSize(att.sizeBytes)}',
                        style: TextStyle(
                          color: widget.foregroundColor.withValues(alpha: 0.75),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.open_in_new,
                  size: 18,
                  color: widget.foregroundColor.withValues(alpha: 0.8),
                ),
              ],
            ),
          ),
        );
    }
  }
}

class _EncryptedVideoDialog extends StatefulWidget {
  const _EncryptedVideoDialog({
    required this.attachment,
    required this.mediaRepository,
    this.conversationId,
  });

  final ChatAttachment attachment;
  final EncryptedMediaRepository mediaRepository;
  final String? conversationId;

  @override
  State<_EncryptedVideoDialog> createState() => _EncryptedVideoDialogState();
}

class _EncryptedVideoDialogState extends State<_EncryptedVideoDialog> {
  DecryptedVideoHandle? _handle;
  Uint8List? _bytes;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _initVideo();
  }

  Future<void> _initVideo() async {
    try {
      final bytes = await widget.mediaRepository.downloadAndDecrypt(
        widget.attachment,
        expectedConversationId: widget.conversationId,
      );
      final handle = await MediaPlatformHelper.createVideoController(
        bytes: bytes,
        filename: widget.attachment.fileName,
      );
      await handle.controller.initialize();
      if (!mounted) {
        await handle.dispose();
        return;
      }
      setState(() {
        _bytes = bytes;
        _handle = handle;
        _loading = false;
      });
      await handle.controller.play();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  void dispose() {
    _handle?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _handle?.controller;
    return AlertDialog(
      title: Text(
        widget.attachment.fileName,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const SizedBox(
                height: 180,
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
                ? Text(_error!)
                : controller == null
                    ? const Text('Video unavailable')
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AspectRatio(
                            aspectRatio: controller.value.aspectRatio > 0
                                ? controller.value.aspectRatio
                                : 16 / 9,
                            child: VideoPlayer(controller),
                          ),
                          const SizedBox(height: 8),
                          VideoProgressIndicator(
                            controller,
                            allowScrubbing: true,
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              ValueListenableBuilder<VideoPlayerValue>(
                                valueListenable: controller,
                                builder: (_, val, _) => IconButton.filled(
                                  onPressed: () {
                                    if (val.isPlaying) {
                                      controller.pause();
                                    } else {
                                      controller.play();
                                    }
                                  },
                                  icon: Icon(
                                    val.isPlaying
                                        ? Icons.pause
                                        : Icons.play_arrow,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
      ),
      actions: [
        if (_bytes != null)
          TextButton.icon(
            onPressed: () async {
              final msg = await MediaPlatformHelper.saveDecryptedFile(
                bytes: _bytes!,
                filename: widget.attachment.fileName,
              );
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Saved: $msg')),
                );
              }
            },
            icon: const Icon(Icons.download),
            label: const Text('Save'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _EncryptedDocumentDialog extends StatefulWidget {
  const _EncryptedDocumentDialog({
    required this.attachment,
    required this.mediaRepository,
    this.conversationId,
  });

  final ChatAttachment attachment;
  final EncryptedMediaRepository mediaRepository;
  final String? conversationId;

  @override
  State<_EncryptedDocumentDialog> createState() =>
      _EncryptedDocumentDialogState();
}

class _EncryptedDocumentDialogState extends State<_EncryptedDocumentDialog> {
  Uint8List? _bytes;
  String? _textPreview;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await widget.mediaRepository.downloadAndDecrypt(
        widget.attachment,
        expectedConversationId: widget.conversationId,
      );
      String? text;
      final name = widget.attachment.fileName.toLowerCase();
      if (name.endsWith('.txt') ||
          name.endsWith('.md') ||
          name.endsWith('.csv') ||
          name.endsWith('.json')) {
        text = utf8.decode(bytes, allowMalformed: true);
        if (text.length > 4000) {
          text = '${text.substring(0, 4000)}\n... (truncated preview)';
        }
      }
      if (!mounted) return;
      setState(() {
        _bytes = bytes;
        _textPreview = text;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final att = widget.attachment;
    return AlertDialog(
      title: Text(att.fileName, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 440,
        child: _loading
            ? const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
                ? Text(_error!)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Size: ${EncryptedMediaRepository.formatSize(att.sizeBytes)}\n'
                        'Type: ${att.mimeType}\n'
                        'SHA-256 verified & AES-256-GCM decrypted on device.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (_textPreview != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          constraints: const BoxConstraints(maxHeight: 240),
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: SingleChildScrollView(
                            child: SelectableText(
                              _textPreview!,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
      ),
      actions: [
        if (_bytes != null)
          FilledButton.icon(
            onPressed: () async {
              final msg = await MediaPlatformHelper.saveDecryptedFile(
                bytes: _bytes!,
                filename: att.fileName,
              );
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Saved: $msg')),
                );
              }
            },
            icon: const Icon(Icons.download),
            label: const Text('Save File'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
