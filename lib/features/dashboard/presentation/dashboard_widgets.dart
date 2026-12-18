import 'package:material_ui/material_ui.dart';

import '../../../core/utils/time_format.dart';
import '../../conversations/data/conversation_repository.dart';
import '../../conversations/domain/conversation_summary.dart';
import '../../conversations/presentation/group_avatar.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';

/// One statistic tile on the dashboard (unread count, chats, groups, ...).
class DashboardStatTile extends StatelessWidget {
  const DashboardStatTile({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
    required this.color,
    this.onTap,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lays the stat tiles out 2-per-row on phones and 4-per-row on wide screens.
class DashboardStatsGrid extends StatelessWidget {
  const DashboardStatsGrid({super.key, required this.tiles});

  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    const spacing = 12.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 640 ? 4 : 2;
        final tileWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final tile in tiles) SizedBox(width: tileWidth, child: tile),
          ],
        );
      },
    );
  }
}

/// A compact conversation row used in the "Recent chats" card.
class DashboardRecentChatTile extends StatelessWidget {
  const DashboardRecentChatTile({
    super.key,
    required this.conversation,
    required this.conversationRepository,
    required this.profileRepository,
    required this.isPeerOnline,
    required this.onTap,
  });

  final ConversationSummary conversation;
  final ConversationRepository conversationRepository;
  final ProfileRepository profileRepository;
  final bool isPeerOnline;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = conversation;

    final preview = c.lastMessagePreview != null
        ? (c.lastMessageIsMine
            ? 'You: ${c.lastMessagePreview}'
            : c.lastMessagePreview!)
        : c.isGroup
            ? '${c.memberCount} members'
            : (c.peerProfile != null
                ? '@${c.peerProfile!.username}'
                : 'Encrypted conversation');
    final timestamp =
        c.lastMessageAt != null ? formatConversationTime(c.lastMessageAt!) : '';

    return ListTile(
      leading: c.isGroup
          ? GroupAvatar(
              conversationRepository: conversationRepository,
              title: c.title,
              avatarPath: c.avatarUrl,
              radius: 22,
            )
          : Stack(
              children: [
                ProfileAvatar(
                  profileRepository: profileRepository,
                  displayName: c.title,
                  avatarPath: c.peerProfile?.avatarUrl,
                  radius: 22,
                ),
                if (isPeerOnline)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: Colors.green,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: theme.colorScheme.surface,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
      title: Text(
        c.title,
        overflow: TextOverflow.ellipsis,
        style: c.unreadCount > 0
            ? const TextStyle(fontWeight: FontWeight.w700)
            : null,
      ),
      subtitle: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (timestamp.isNotEmpty)
            Text(
              timestamp,
              style: theme.textTheme.labelSmall?.copyWith(
                color: c.unreadCount > 0 ? theme.colorScheme.primary : null,
              ),
            ),
          if (c.unreadCount > 0) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '${c.unreadCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
      onTap: onTap,
    );
  }
}
