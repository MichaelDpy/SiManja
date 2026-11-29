import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';

import '../models/sync_failure.dart';
import 'firebase_environment.dart';

enum DiagnosticSource {
  auth,
  firestore,
  functions,
  plugin,
  framework,
  runtime,
  app,
}

enum DiagnosticOperation {
  bootstrap,
  exportPreparation,
  signIn,
  signUp,
  resetPassword,
  signOut,
  passwordPolicy,
  authStream,
  profileLoad,
  profileSave,
  transactionWatch,
  transactionWrite,
  csvExport,
  deletionStatus,
  deletionRequest,
  deletionCancel,
  deletionPersistence,
  googleDisconnect,
  frameworkError,
  uncaughtError,
}

/// Contains only a closed vocabulary and random identifiers. No raw exception,
/// stack, UID, request body, path, or user-provided context is retained.
class DiagnosticEvent {
  const DiagnosticEvent._({
    required this.source,
    required this.operation,
    required this.code,
    required this.correlationId,
    required this.occurredAt,
    required this.unhandled,
    this.serverCorrelationId,
  });

  final DiagnosticSource source;
  final DiagnosticOperation operation;
  final String code;
  final String correlationId;
  final String? serverCorrelationId;
  final DateTime occurredAt;
  final bool unhandled;

  Map<String, Object> toJson() => {
    'schema': 'simanja.diagnostic.v1',
    'source': source.name,
    'operation': operation.name,
    'code': code,
    'correlationId': correlationId,
    'serverCorrelationId': ?serverCorrelationId,
    'occurredAt': occurredAt.toUtc().toIso8601String(),
    'unhandled': unhandled,
  };
}

/// Local diagnostics only: bounded RAM, 15 minute retention, no transport/disk.
/// Disabling diagnostics also clears buffered events. It never changes results
/// or retries the business operation. Platform/SDK logging is outside this API.
class AppDiagnostics {
  AppDiagnostics({
    this.capacity = 80,
    this.maxAge = const Duration(minutes: 15),
    DateTime Function()? clock,
    bool? enabled,
  }) : assert(capacity > 0),
       assert(maxAge > Duration.zero),
       _clock = clock ?? DateTime.now,
       _enabled =
           enabled ??
           const bool.fromEnvironment(
             'SIMANJA_DIAGNOSTICS_ENABLED',
             defaultValue: true,
           );

  static final instance = AppDiagnostics();
  final int capacity;
  final Duration maxAge;
  final DateTime Function() _clock;
  final _events = Queue<DiagnosticEvent>();
  bool _enabled;

  bool get enabled => _enabled;
  set enabled(bool value) {
    _enabled = value;
    if (!value) clear();
  }

  List<DiagnosticEvent> get events {
    _expire(_clock().toUtc());
    return List.unmodifiable(_events);
  }

  void clear() => _events.clear();

  void _expire(DateTime now) {
    while (_events.isNotEmpty &&
        now.difference(_events.first.occurredAt) >= maxAge) {
      _events.removeFirst();
    }
  }

  DiagnosticEvent? recordError(
    Object error, {
    required DiagnosticOperation operation,
    DiagnosticSource? source,
    bool unhandled = false,
  }) {
    if (!_enabled) return null;
    try {
      final now = _clock().toUtc();
      _expire(now);
      final random = Random.secure();
      final event = DiagnosticEvent._(
        source: source ?? _source(error),
        operation: operation,
        code: diagnosticErrorCode(error),
        correlationId:
            'diag_${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}',
        serverCorrelationId: _serverCorrelation(error),
        occurredAt: now,
        unhandled: unhandled,
      );
      if (_events.length >= capacity) _events.removeFirst();
      _events.addLast(event);
      return event;
    } catch (_) {
      // Observability must never break sign-in, financial writes, or error hooks.
      return null;
    }
  }

  static DiagnosticSource _source(Object error) => switch (error) {
    FirebaseAuthException() => DiagnosticSource.auth,
    FirebaseFunctionsException() => DiagnosticSource.functions,
    FirebaseException(plugin: 'cloud_firestore') => DiagnosticSource.firestore,
    PlatformException() || MissingPluginException() => DiagnosticSource.plugin,
    SyncFailure() => DiagnosticSource.firestore,
    _ => DiagnosticSource.app,
  };

  static String? _serverCorrelation(Object error) {
    if (error is! FirebaseFunctionsException) return null;
    final details = error.details;
    final value = details is Map ? details['correlationId'] : null;
    return value is String && RegExp(r'^diag_[0-9a-f]{32}$').hasMatch(value)
        ? value
        : null;
  }
}

/// A strict projection, not a regex scrub of exception messages.
String diagnosticErrorCode(Object error) {
  if (error is FirebaseConfigException) return 'invalid-configuration';
  if (error is TimeoutException) return 'deadline-exceeded';
  if (error is MissingPluginException) return 'missing-plugin';
  if (error is FormatException || error is ArgumentError) return 'invalid-data';
  if (error is SyncFailure) {
    return switch (error.kind) {
      SyncFailureKind.permissionDenied => 'permission-denied',
      SyncFailureKind.unauthenticated => 'unauthenticated',
      SyncFailureKind.unavailable => 'unavailable',
      SyncFailureKind.timeout => 'deadline-exceeded',
      SyncFailureKind.unknown => 'unknown',
    };
  }
  if (error is FirebaseAuthException &&
      error.code == 'internal-error' &&
      (error.message?.contains('CONFIGURATION_NOT_FOUND') ?? false)) {
    return 'configuration-not-found';
  }
  final code = error is FirebaseException
      ? error.code
      : error is PlatformException
      ? error.code
      : '';
  const allowed = {
    'configuration-not-found',
    'invalid-api-key',
    'app-not-authorized',
    'operation-not-allowed',
    'invalid-email',
    'email-already-in-use',
    'weak-password',
    'password-does-not-meet-requirements',
    'invalid-credential',
    'invalid-login-credentials',
    'wrong-password',
    'user-not-found',
    'user-disabled',
    'network-request-failed',
    'too-many-requests',
    'quota-exceeded',
    'requires-recent-login',
    'user-token-expired',
    'invalid-user-token',
    'permission-denied',
    'unauthenticated',
    'unavailable',
    'deadline-exceeded',
    'internal',
    'internal-error',
    'failed-precondition',
    'invalid-argument',
    'not-found',
    'resource-exhausted',
    'cancelled',
    'aborted',
    'already-exists',
    'unimplemented',
    'data-loss',
    'unknown',
    'google-unavailable',
    'auth-cancelled',
  };
  return allowed.contains(code) ? code : 'unknown';
}
