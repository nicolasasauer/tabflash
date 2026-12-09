import 'package:material_ui/material_ui.dart';

import 'ui/flasher_controller.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = FlasherController()..init();
  runApp(TabFlashApp(controller: controller));
}

class TabFlashApp extends StatelessWidget {
  const TabFlashApp({super.key, required this.controller});
  final FlasherController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TabFlash',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.teal,
        brightness: Brightness.dark,
      ),
      home: HomePage(controller: controller),
    );
  }
}
