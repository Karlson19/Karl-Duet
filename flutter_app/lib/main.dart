import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/shell_screen.dart';
import 'state/app_controller.dart';
import 'theme/ops_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const EmailBotApp());
}

class EmailBotApp extends StatefulWidget {
  final AppController? controller;

  const EmailBotApp({super.key, this.controller});

  @override
  State<EmailBotApp> createState() => _EmailBotAppState();
}

class _EmailBotAppState extends State<EmailBotApp> {
  late final AppController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    if (_ownsController) {
      _controller.init();
    }
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => MaterialApp(
        title: 'Karl Duet',
        debugShowCheckedModeBanner: false,
        theme: OpsTheme.light(),
        darkTheme: OpsTheme.dark(),
        themeMode: _controller.isDarkMode ? ThemeMode.dark : ThemeMode.light,
        builder: (context, child) {
          final isDark = Theme.of(context).brightness == Brightness.dark;
          final navSurface = isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight;
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
              statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarDividerColor: Colors.transparent,
              systemNavigationBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
              systemNavigationBarContrastEnforced: false,
            ),
            child: ColoredBox(
              color: navSurface,
              child: SafeArea(
                top: false,
                left: true,
                right: true,
                bottom: true,
                child: ClipRect(child: child ?? const SizedBox.shrink()),
              ),
            ),
          );
        },
        home: ShellScreen(controller: _controller),
      ),
    );
  }
}
