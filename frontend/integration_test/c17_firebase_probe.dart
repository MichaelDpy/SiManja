// Standalone, opt-in Android QA entrypoint. Build/run on a separate QA package;
// this does not use integration_test's runner or alter application routes.
import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/csv_exporter.dart';
import 'package:simanja/core/firebase_bootstrap.dart';
import 'package:simanja/core/firebase_environment.dart';
import 'package:simanja/core/report_controller.dart';
import 'package:simanja/core/session_controller.dart';
import 'package:simanja/core/transaction_report.dart';
import 'package:simanja/models/transaction_model.dart';
import 'package:simanja/repositories/profile_repository.dart';
import 'package:simanja/repositories/transaction_repository.dart';
import 'package:simanja/services/ai_chat_controller.dart';
import 'package:simanja/services/auth_service.dart';

void check(bool condition, String label) {
  if (!condition) throw StateError(label);
  debugPrint('C17_NATIVE_CHECK $label');
}

Future<void> waitFor(bool Function() ready, String label) async {
  final deadline = DateTime.now().add(const Duration(seconds: 35));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) throw StateError('$label-timeout');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  check(true, label);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kReleaseMode || !const bool.fromEnvironment('C17_NATIVE_TEST')) {
    throw StateError('c17-debug-opt-in-required');
  }
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('C17 isolated SDK QA'))),
    ),
  );
  try {
    await journey();
    debugPrint('C17_NATIVE_PASS');
  } catch (error) {
    debugPrint(
      'C17_NATIVE_FAIL ${error is FirebaseException ? error.code : error.runtimeType}',
    );
    if (error is StateError &&
        RegExp(r'^[a-z0-9-]+$').hasMatch(error.message)) {
      debugPrint('C17_NATIVE_ASSERT ${error.message}');
    }
  }
}

Future<void> journey() async {
  final config = FirebaseEnvironmentConfig.fromEnvironment();
  check(
    config.usesEmulators &&
        config.projectId == 'demo-simanja' &&
        config.authPort == 9198 &&
        config.firestorePort == 8488 &&
        config.functionsPort == 5198 &&
        [
          '10.0.2.2',
          '127.0.0.1',
        ].contains(config.resolveEmulatorHost(isAndroidDevice: true)),
    'isolated-loopback-demo-config',
  );
  await FirebaseBootstrap.initialize();
  check(
    FirebaseBootstrap.config!.usesEmulators,
    'production-bootstrap-with-local-app-check-policy',
  );
  final auth = FirebaseBootstrap.auth;
  final db = FirebaseBootstrap.firestore;
  final state = AppState.forTesting(
    profiles: FirestoreProfileRepository(db),
    transactions: FirestoreTransactionRepository(db),
  );
  final session = SessionController(AuthService(auth), state: state);
  final report = ReportController(state);
  final chat = AiChatController(session: session);
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final emailA = 'c17-a-$stamp@example.test';
  final emailB = 'c17-b-$stamp@example.test';
  const password = 'C17-Synthetic-Password123!';
  TransactionModel row(String id, double amount, {bool income = true}) =>
      TransactionModel(
        id: id,
        category: income ? 'Gaji' : 'Makanan',
        description: 'C17 $id fixture',
        amount: amount,
        isIncome: income,
        date: DateTime.utc(2026, 11, 29),
      );
  try {
    final uidA = (await auth.createUserWithEmailAndPassword(
      email: emailA,
      password: password,
    )).user!.uid;
    await waitFor(
      () =>
          session.user?.uid == uidA &&
          state.profileReady &&
          state.transactionsServerConfirmed,
      'auth-a-loads-real-profile-and-stream',
    );
    await state.updateProfile(
      newName: 'QA Owner A',
      newEmail: emailA,
      newPhone: '',
      newAddress: '',
      newCity: '',
      newJob: '',
      newIncome: 0,
    );
    check(state.name == 'QA Owner A', 'profile-a-confirmed');
    await state.addTransaction(row('income', 1000));
    await state.addTransaction(row('expense', 250, income: false));
    await state.addTransaction(row('bonus', 500));
    await waitFor(
      () => state.transactionsServerConfirmed && state.transactions.length == 3,
      'crud-create-confirmed-three-records',
    );
    check(
      report.report.income == BigInt.from(1500) &&
          report.report.expense == BigInt.from(250),
      'domain-full-report-exact-totals',
    );
    report.configure(ReportCriteria(search: 'expense'));
    check(
      report.report.rows.length == 1 &&
          report.report.expense == BigInt.from(250),
      'report-filter-matches-source',
    );
    report.configure(ReportCriteria());
    final expense = state.transactions.firstWhere((t) => t.id == 'expense');
    await state.updateTransaction('expense', expense.copyWith(amount: 300));
    await waitFor(
      () =>
          state.transactionsServerConfirmed &&
          report.report.expense == BigInt.from(300),
      'edit-reaches-report',
    );
    final bonus = state.transactions.firstWhere((t) => t.id == 'bonus');
    await state.deleteTransaction('bonus', previous: bonus);
    await waitFor(
      () => state.transactionsServerConfirmed && state.transactions.length == 2,
      'delete-reaches-report',
    );
    check(
      report.report.income - report.report.expense == BigInt.from(700),
      'report-after-edit-delete',
    );
    final frozen = report.captureExport();
    final leaseA = state.exportLease;
    final csv = utf8.decode(CsvExporter.encode(frozen.rows, 'C17 synthetic'));
    check(
      csv.contains('# Jumlah baris: 2') && csv.contains('300'),
      'real-domain-csv-complete',
    );

    await db.disableNetwork();
    await waitFor(
      () => state.transactionsFromCache,
      'sdk-offline-metadata-observed',
    );
    var blocked = false;
    try {
      report.captureExport();
    } on StateError {
      blocked = true;
    }
    check(
      blocked && report.report.rows.length == 2,
      'offline-keeps-rows-blocks-unconfirmed-export',
    );
    await db.enableNetwork();
    await waitFor(
      () => state.transactionsServerConfirmed,
      'sdk-reconnect-server-confirmed',
    );

    await auth.signOut();
    await waitFor(
      () => session.user == null && state.sessionUid == null,
      'logout-clears-domain-session',
    );
    check(
      report.report.rows.isEmpty &&
          !leaseA.isActive &&
          !frozen.source.sameInput(state.reportSource),
      'old-report-and-file-lease-not-current',
    );
    final uidB = (await auth.createUserWithEmailAndPassword(
      email: emailB,
      password: password,
    )).user!.uid;
    await waitFor(
      () =>
          session.user?.uid == uidB &&
          state.profileReady &&
          state.transactionsServerConfirmed,
      'auth-b-loads-separate-profile-and-stream',
    );
    check(
      state.name != 'QA Owner A' && report.report.rows.isEmpty,
      'b-does-not-inherit-a-data',
    );
    var crossUidDenied = false;
    try {
      await db.doc('users/$uidA').get(const GetOptions(source: Source.server));
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      crossUidDenied = true;
    }
    check(crossUidDenied, 'real-sdk-cross-uid-read-denied');
    await state.addTransaction(row('private-b', 73));
    await waitFor(
      () => state.transactionsServerConfirmed && state.transactions.length == 1,
      'b-write-confirmed',
    );
    check(report.report.income == BigInt.from(73), 'b-report-isolated');
    await auth.signOut();
    await waitFor(() => state.sessionUid == null, 'b-logout-clears-domain');
    await auth.signInWithEmailAndPassword(email: emailA, password: password);
    await waitFor(
      () =>
          state.sessionUid == uidA &&
          state.profileReady &&
          state.transactionsServerConfirmed &&
          state.transactions.length == 2,
      'a-relogin-restores-only-a-records',
    );
    check(
      state.name == 'QA Owner A' &&
          report.report.income - report.report.expense == BigInt.from(700),
      'a-profile-and-report-persist',
    );
    chat.setDraft('Synthetic local draft');
    await chat.send();
    check(
      chat.authorized &&
          !chat.available &&
          chat.messages.isEmpty &&
          chat.error != null,
      'deferred-ai-is-unavailable-with-no-fake-answer',
    );
    final activeLease = state.exportLease;
    state.suspendSessionData();
    check(
      !chat.authorized &&
          chat.draft.isEmpty &&
          report.report.rows.isEmpty &&
          !activeLease.isActive,
      'deletion-suspension-clears-chat-and-report',
    );
    var mutationBlocked = false;
    try {
      await state.addTransaction(row('blocked', 1));
    } catch (_) {
      mutationBlocked = true;
    }
    check(mutationBlocked, 'suspended-session-cannot-start-data-write');
  } finally {
    chat.dispose();
    report.dispose();
    session.dispose();
    await auth.signOut();
    await state.clearSession();
    state.dispose();
    await db.terminate();
  }
  check(true, 'qa-resources-closed');
}
