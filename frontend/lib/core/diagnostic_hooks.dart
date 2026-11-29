import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'app_diagnostics.dart';

/// Hooks cover framework errors and unhandled root-isolate Dart errors only.
/// They do not detect native OS crashes or errors in other isolates.
class DiagnosticHooks {
  DiagnosticHooks._(this._previousFlutter, this._previousPlatform);
  final FlutterExceptionHandler? _previousFlutter;
  final ErrorCallback? _previousPlatform;
  static DiagnosticHooks? _installed;

  static DiagnosticHooks install({AppDiagnostics? diagnostics}) {
    if (_installed != null) return _installed!;
    final store = diagnostics ?? AppDiagnostics.instance;
    final hooks = DiagnosticHooks._(
      FlutterError.onError,
      PlatformDispatcher.instance.onError,
    );
    _installed = hooks;
    FlutterError.onError = (details) {
      final event = store.recordError(
        details.exception,
        operation: DiagnosticOperation.frameworkError,
        source: DiagnosticSource.framework,
      );
      // Preserve the previous framework handler with a sanitized error only.
      // Default presentError must not dump raw messages/stacks into device logs.
      hooks._previousFlutter?.call(
        FlutterErrorDetails(
          exception: StateError(
            'SIMANJA framework error; reference: '
            '${event?.correlationId ?? 'unavailable'}',
          ),
          stack: StackTrace.empty,
          library: 'SIMANJA',
        ),
      );
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      final event = store.recordError(
        error,
        operation: DiagnosticOperation.uncaughtError,
        source: DiagnosticSource.runtime,
        unhandled: true,
      );
      try {
        hooks._previousPlatform?.call(
          StateError(
            'SIMANJA unhandled Dart error; reference: '
            '${event?.correlationId ?? 'unavailable'}',
          ),
          StackTrace.empty,
        );
      } catch (_) {
        // Never recurse through another handler or print the original error.
      }
      return true;
    };
    return hooks;
  }

  @visibleForTesting
  void restore() {
    if (!identical(_installed, this)) return;
    FlutterError.onError = _previousFlutter;
    PlatformDispatcher.instance.onError = _previousPlatform;
    _installed = null;
  }
}
