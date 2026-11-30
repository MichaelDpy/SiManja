import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';

import 'app_check_policy.dart';

/// SDK 0.5.2 provider API. Debug tokens are generated/managed by the SDK/Console,
/// never read from source, Dart defines, application logs or diagnostics here.
Future<void> activateFirebaseAppCheck(
  FirebaseApp app,
  AppCheckPolicy policy,
) async {
  if (policy.mode == AppCheckMode.localEmulator) return;
  final debug = policy.mode == AppCheckMode.debug;
  await FirebaseAppCheck.instanceFor(app: app).activate(
    providerAndroid: debug
        ? const AndroidDebugProvider()
        : const AndroidPlayIntegrityProvider(),
    providerApple: debug
        ? const AppleDebugProvider()
        : const AppleAppAttestWithDeviceCheckFallbackProvider(),
    providerWeb: policy.webSiteKey.isEmpty
        ? null
        : ReCaptchaV3Provider(policy.webSiteKey),
  );
}
