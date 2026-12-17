import 'local_message_cache.dart';

class LocalMessageCacheFactory {
  LocalMessageCacheFactory._();

  static LocalMessageCache forUser(String userId) =>
      LocalMessageCache(userId: userId);
}
