String formatClockTime(DateTime dt) {
  final local = dt.toLocal();
  final h = local.hour.toString().padLeft(2, '0');
  final m = local.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

String formatConversationTime(DateTime dt, {DateTime? now}) {
  final local = dt.toLocal();
  final ref = (now ?? DateTime.now()).toLocal();
  final today = DateTime(ref.year, ref.month, ref.day);
  final date = DateTime(local.year, local.month, local.day);
  final diffDays = today.difference(date).inDays;

  if (diffDays == 0) {
    return formatClockTime(local);
  }
  if (diffDays == 1) {
    return 'Yesterday';
  }
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[local.month - 1]} ${local.day}';
}

String formatLastSeen(DateTime? lastSeen, {DateTime? now}) {
  if (lastSeen == null) return 'Last seen recently';
  final local = lastSeen.toLocal();
  final ref = (now ?? DateTime.now()).toLocal();
  final diff = ref.difference(local);

  if (diff.inSeconds < 60) {
    return 'Last seen just now';
  }
  if (diff.inMinutes < 60) {
    return 'Last seen ${diff.inMinutes}m ago';
  }
  final today = DateTime(ref.year, ref.month, ref.day);
  final date = DateTime(local.year, local.month, local.day);
  final diffDays = today.difference(date).inDays;
  if (diffDays == 0) {
    return 'Last seen today at ${formatClockTime(local)}';
  }
  if (diffDays == 1) {
    return 'Last seen yesterday at ${formatClockTime(local)}';
  }
  return 'Last seen ${formatConversationTime(local, now: ref)}';
}
