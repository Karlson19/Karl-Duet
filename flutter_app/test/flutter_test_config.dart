import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every test measures with the font of a real phone. The stand-in font is twice as wide, so it finds
/// overflows nobody will see and hides the ones they will.
Future<void> testExecutable(FutureOr<void> Function() run) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fonts = Directory('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  if (fonts.existsSync()) {
    final text = FontLoader('Roboto'), icons = FontLoader('MaterialIcons');
    for (final f in fonts.listSync().whereType<File>()) {
      final bytes = Future.value(ByteData.sublistView(f.readAsBytesSync()));
      if (f.path.contains('/Roboto-')) text.addFont(bytes);
      if (f.path.contains('/MaterialIcons')) icons.addFont(bytes);
    }
    await text.load();
    await icons.load();
  }
  await run();
}
