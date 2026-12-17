import 'package:material_ui/material_ui.dart';

import '../data/profile_repository.dart';

class ProfileAvatar extends StatefulWidget {
  const ProfileAvatar({
    super.key,
    required this.profileRepository,
    required this.displayName,
    this.avatarPath,
    this.radius = 24,
  });

  final ProfileRepository profileRepository;
  final String displayName;
  final String? avatarPath;
  final double radius;

  @override
  State<ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<ProfileAvatar> {
  Future<String?>? _urlFuture;

  @override
  void initState() {
    super.initState();
    _urlFuture = widget.profileRepository.resolveAvatarUrl(widget.avatarPath);
  }

  @override
  void didUpdateWidget(covariant ProfileAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatarPath != widget.avatarPath) {
      _urlFuture =
          widget.profileRepository.resolveAvatarUrl(widget.avatarPath);
    }
  }

  String get _initials {
    final trimmed = widget.displayName.trim();
    if (trimmed.isEmpty) return '?';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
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
          backgroundColor: theme.colorScheme.primaryContainer,
          child: Text(
            _initials,
            style: TextStyle(
              color: theme.colorScheme.onPrimaryContainer,
              fontWeight: FontWeight.w600,
              fontSize: widget.radius * 0.72,
            ),
          ),
        );
      },
    );
  }
}
