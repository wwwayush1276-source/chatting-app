import 'package:material_ui/material_ui.dart';

import '../../../../core/utils/time_format.dart';
import '../../../media/data/encrypted_media_repository.dart';
import '../../../media/presentation/encrypted_attachment_view.dart';
import '../../domain/decrypted_message.dart';

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.currentUserId,
    this.mediaRepository,
    this.senderName,
    this.peerDisplayName,
    this.isSearchHighlighted = false,
    this.onLongPressOrMenu,
    this.onTapReaction,
  });

  final DecryptedMessage message;
  final String currentUserId;
  final EncryptedMediaRepository? mediaRepository;
  final String? senderName;
  final String? peerDisplayName;
  final bool isSearchHighlighted;
  final VoidCallback? onLongPressOrMenu;
  final void Function(String emoji)? onTapReaction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMine = message.isMine;
    final bgColor = message.decryptionError
        ? theme.colorScheme.errorContainer
        : isMine
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHighest;
    final fgColor = message.decryptionError
        ? theme.colorScheme.onErrorContainer
        : isMine
            ? theme.colorScheme.onPrimaryContainer
            : theme.colorScheme.onSurface;

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
          child: Column(
            crossAxisAlignment:
                isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onLongPress: onLongPressOrMenu,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(vertical: 9, horizontal: 13),
                  decoration: BoxDecoration(
                    color: bgColor,
                    border: isSearchHighlighted
                        ? Border.all(
                            color: theme.colorScheme.tertiary,
                            width: 2,
                          )
                        : null,
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(16),
                      topRight: const Radius.circular(16),
                      bottomLeft: Radius.circular(isMine ? 16 : 4),
                      bottomRight: Radius.circular(isMine ? 4 : 16),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: isMine
                        ? CrossAxisAlignment.end
                        : CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!isMine && senderName != null && !message.isDeleted) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            senderName!,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                      if (message.replyToSnippet != null &&
                          !message.isDeleted) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: fgColor.withValues(alpha: 0.08),
                            border: Border(
                              left: BorderSide(
                                color: theme.colorScheme.primary,
                                width: 3,
                              ),
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                message.replyToSenderId == currentUserId
                                    ? 'You'
                                    : (peerDisplayName ?? 'Reply'),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                message.replyToSnippet!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: fgColor.withValues(alpha: 0.85),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (message.attachment != null && !message.isDeleted) ...[
                        if (mediaRepository != null)
                          EncryptedAttachmentView(
                            attachment: message.attachment!,
                            mediaRepository: mediaRepository!,
                            foregroundColor: fgColor,
                            conversationId: message.conversationId,
                          )
                        else
                          Text(
                            message.previewText,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: fgColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        if (message.body.isNotEmpty) const SizedBox(height: 6),
                      ],
                      if (message.body.isNotEmpty ||
                          message.attachment == null ||
                          message.isDeleted)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Flexible(
                              child: SelectableText(
                                message.body,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: message.isDeleted
                                      ? fgColor.withValues(alpha: 0.65)
                                      : fgColor,
                                  fontStyle: message.isDeleted
                                      ? FontStyle.italic
                                      : FontStyle.normal,
                                ),
                              ),
                            ),
                            if (onLongPressOrMenu != null &&
                                !message.isDeleted)
                              Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: onLongPressOrMenu,
                                  child: Icon(
                                    Icons.more_horiz,
                                    size: 16,
                                    color: fgColor.withValues(alpha: 0.6),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_outline,
                            size: 11,
                            color: fgColor.withValues(alpha: 0.65),
                          ),
                          if (message.isEdited) ...[
                            const SizedBox(width: 4),
                            Text(
                              'edited',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: fgColor.withValues(alpha: 0.7),
                                fontSize: 10,
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          Text(
                            formatClockTime(message.createdAt),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: fgColor.withValues(alpha: 0.75),
                              fontSize: 11,
                            ),
                          ),
                          if (isMine && !message.isDeleted) ...[
                            const SizedBox(width: 4),
                            _DeliveryTickIcon(
                              status: message.deliveryStatus,
                              baseColor: fgColor,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (message.reactions.isNotEmpty && !message.isDeleted) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: message.reactions.entries.map((entry) {
                    final reactedByMe = entry.value.contains(currentUserId);
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: onTapReaction != null
                          ? () => onTapReaction!(entry.key)
                          : null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: reactedByMe
                              ? theme.colorScheme.secondaryContainer
                              : theme.colorScheme.surfaceContainerHighest,
                          border: Border.all(
                            color: reactedByMe
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outlineVariant,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${entry.key} ${entry.value.length}',
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DeliveryTickIcon extends StatelessWidget {
  const _DeliveryTickIcon({
    required this.status,
    required this.baseColor,
  });

  final MessageDeliveryStatus status;
  final Color baseColor;

  @override
  Widget build(BuildContext context) {
    switch (status) {
      case MessageDeliveryStatus.queued:
        return Icon(
          Icons.schedule,
          size: 13,
          color: baseColor.withValues(alpha: 0.7),
        );
      case MessageDeliveryStatus.failed:
        return Icon(
          Icons.error_outline,
          size: 14,
          color: Theme.of(context).colorScheme.error,
        );
      case MessageDeliveryStatus.sent:
        return Icon(
          Icons.check,
          size: 14,
          color: baseColor.withValues(alpha: 0.7),
        );
      case MessageDeliveryStatus.delivered:
        return Icon(
          Icons.done_all,
          size: 14,
          color: baseColor.withValues(alpha: 0.7),
        );
      case MessageDeliveryStatus.read:
        return const Icon(
          Icons.done_all,
          size: 14,
          color: Colors.lightBlueAccent,
        );
    }
  }
}
