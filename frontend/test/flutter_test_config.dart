import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  GoogleFonts.config.allowRuntimeFetching = false;
  // Setiap FontLoader mengirim `fontsChange`; bila tiba di akhir test, frame
  // relayout-nya tertinggal ("animation is still running"). Abaikan pesannya.
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SystemChannels.system.setMessageHandler((_) async => null);
  });
  await testMain();
}
