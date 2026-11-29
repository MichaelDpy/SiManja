import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/core/app_diagnostics.dart';
import 'package:simanja/core/diagnostic_hooks.dart';

void main() {
  test(
    'framework and root-isolate hooks forward only sanitized diagnostics',
    () {
      final oldFlutter = FlutterError.onError;
      final oldPlatform = PlatformDispatcher.instance.onError;
      final forwarded = <String>[];
      FlutterError.onError = (details) {
        forwarded.add(details.exception.toString());
        expect(details.stack, StackTrace.empty);
        expect(details.context, isNull);
        expect(details.informationCollector, isNull);
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        forwarded.add(error.toString());
        expect(stack, StackTrace.empty);
        return false;
      };
      final store = AppDiagnostics();
      final hooks = DiagnosticHooks.install(diagnostics: store);
      try {
        expect(identical(hooks, DiagnosticHooks.install()), isTrue);
        FlutterError.onError!(
          FlutterErrorDetails(
            exception: StateError('private@example.test token=secret'),
            stack: StackTrace.fromString('/private/path'),
            library: 'user-provided library',
            informationCollector: () => [ErrorDescription('password=secret')],
          ),
        );
        expect(
          PlatformDispatcher.instance.onError!(
            StateError('private@example.test token=secret'),
            StackTrace.current,
          ),
          isTrue,
        );
        expect(store.events, hasLength(2));
        expect(store.events.first.source, DiagnosticSource.framework);
        expect(store.events.last.source, DiagnosticSource.runtime);
        expect(store.events.last.unhandled, isTrue);
        expect(forwarded.join(), isNot(contains('secret')));
        expect(forwarded.join(), isNot(contains('private')));
        store.enabled = false;
        expect(
          PlatformDispatcher.instance.onError!(
            StateError('secret'),
            StackTrace.current,
          ),
          isTrue,
        );
        expect(store.events, isEmpty);
      } finally {
        hooks.restore();
        FlutterError.onError = oldFlutter;
        PlatformDispatcher.instance.onError = oldPlatform;
      }
    },
  );
}
