import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/shell_screen.dart';
import 'state/app_controller.dart';
import 'widgets/calm.dart';
import 'theme/ops_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Never awaited: after an update or a restart this runs with no window yet, and Android only
  // answers once there is one. Waiting here would leave "Hey Jarvis" off and the app blank.
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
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
  AppLifecycleListener? _lifecycle;

  static bool _seen(AppLifecycleState? s) => s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    if (_ownsController) {
      // Started in the background, by "Hey Jarvis" or after a restart, it has no state yet
      _controller.onScreen = _seen(WidgetsBinding.instance.lifecycleState);
      _lifecycle = AppLifecycleListener(onStateChange: (s) => _controller.setOnScreen(_seen(s)));
      _controller.init();
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  static final _light = OpsTheme.light();
  static final _dark = OpsTheme.dark();

  @override
  Widget build(BuildContext context) {
    // Only dark or light matters up here; the screens follow everything else themselves
    return _DarkMode(
      controller: _controller,
      builder: (dark) => MaterialApp(
        title: 'Karl Duet',
        debugShowCheckedModeBanner: false,
        theme: _light,
        darkTheme: _dark,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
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
                child: ClipRect(
                  child: ListenableBuilder(
                    listenable: _controller,
                    builder: (context, page) => ServerReach(
                      lost: _controller.errorMessage != null,
                      trying: _controller.isLoading,
                      retry: () async {
                        if (await _controller.refreshAll()) await _controller.loadRest();
                      },
                      child: page!,
                    ),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          );
        },
        home: ShellScreen(controller: _controller),
      ),
    );
  }
}

class _DarkMode extends StatefulWidget {
  final AppController controller;
  final Widget Function(bool dark) builder;

  const _DarkMode({required this.controller, required this.builder});

  @override
  State<_DarkMode> createState() => _DarkModeState();
}

class _DarkModeState extends State<_DarkMode> {
  late bool _dark = widget.controller.isDarkMode;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_look);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_look);
    super.dispose();
  }

  void _look() {
    if (widget.controller.isDarkMode != _dark) setState(() => _dark = widget.controller.isDarkMode);
  }

  @override
  Widget build(BuildContext context) => widget.builder(_dark);
}
