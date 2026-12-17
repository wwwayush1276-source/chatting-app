import 'package:material_ui/material_ui.dart';

import '../data/conversation_repository.dart';

class GroupAvatar extends StatefulWidget {
  const GroupAvatar({
    super.key,
    required this.conversationRepository,
    required this.title,
    this.avatarPath,
    this.radius = 24,
  });

  final ConversationRepository conversationRepository;
  final String title;
  final String? avatarPath;
  final double radius;

  @override
  State<GroupAvatar> createState() => _GroupAvatarState();
}

class _GroupAvatarState extends State<GroupAvatar> {
  Future<String?>? _urlFuture;

  @override
  void initState() {
    super.initState();
    _urlFuture =
        widget.conversationRepository.resolveGroupAvatarUrl(widget.avatarPath);
  }

  @override
  void didUpdateWidget(covariant GroupAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatarPath != widget.avatarPath) {
      _urlFuture =
          widget.conversationRepository.resolveGroupAvatarUrl(widget.avatarPath);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder<String?>(
      future: _urlFuture,
      builder: (context, snapshot) {
        final url = snapshot.data;
        if (url != null && url.isNotEmpty) {
          return CircleAvatar(
            radius: widget.radius,
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
            backgroundImage: NetworkImage(url),
          );
        }
        return CircleAvatar(
          radius: widget.radius,
          backgroundColor: theme.colorScheme.tertiaryContainer,
          child: Icon(
            Icons.group,
            size: widget.radius * 0.95,
            color: theme.colorScheme.onTertiaryContainer,
          ),
        );
      },
    );
  }
}
