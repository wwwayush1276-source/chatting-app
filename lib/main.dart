import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/config/env.dart';
import 'core/supabase/supabase_client.dart';
import 'core/theme/theme_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppEnv.load();
  await SupabaseBootstrap.initialize();
  final themeController = ThemeController();
  await themeController.load();
  runApp(SecureChatApp(themeController: themeController));
}
