import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/models/transaction_model.dart';
import 'package:simanja/screens/analytics_page.dart';
import 'package:simanja/screens/main_shell.dart';
import 'package:simanja/services/report_notifications.dart';

import 'support/memory_history.dart';
import 'support/memory_profiles.dart';

NotificationResponse response(String? payload, {int id = 5}) =>
    NotificationResponse(
      notificationResponseType: NotificationResponseType.selectedNotification,
      id: id,
      payload: payload,
    );

void main() {
  setUpAll(() => initializeDateFormatting('id_ID'));
  tearDown(() => openAnalyticsRequest.value = null);

  test(
    'monthly payload uses scheduled calendar month, including year rollover',
    () {
      expect(
        ReportAnalyticsRequest.fromResponse(response('2026-12-10T01:57:00'))
            .month,
        DateTime(2026, 11),
      );
      expect(
        ReportAnalyticsRequest.fromResponse(
          response('2027-01-01T08:00:00', id: 8),
        ).month,
        DateTime(2026, 12),
      );
      expect(
        ReportAnalyticsRequest.fromResponse(response('2024-03-10T08:00:00'))
            .month,
        DateTime(2024, 2),
      );
      for (final payload in [null, '', 'invalid']) {
        expect(
          ReportAnalyticsRequest.fromResponse(response(payload)).month,
          isNull,
        );
      }
      expect(
        ReportAnalyticsRequest.fromResponse(
          response('2026-12-10T01:57:00', id: 1),
        ).month,
        isNull,
      );
    },
  );

  for (final cold in [true, false]) {
    testWidgets(
      '${cold ? 'cold queued' : 'warm'} monthly tap opens November only; back preserves default',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final state = AppState.instance;
        await state.clearSession();
        state.useProfileRepository(MemoryProfiles());
        state.useTransactionRepository(
          MemoryHistory()
            ..rows['A'] = [
              for (final month in [10, 11, 12])
                TransactionModel(
                  id: '$month',
                  description: 'Month $month',
                  category: 'Category $month',
                  amount: month * 1000.0,
                  isIncome: false,
                  date: DateTime(2026, month, 15),
                ),
            ],
        );
        await state.beginSession('A', 'a@example.test');
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await state.clearSession();
        });
        if (cold) {
          handleReportNotificationResponse(response('2026-12-10T01:57:00'));
        }
        await tester.pumpWidget(const MaterialApp(home: MainShell()));
        await tester.pumpAndSettle();
        if (!cold) {
          handleReportNotificationResponse(response('2026-12-10T01:57:00'));
          await tester.pumpAndSettle();
        }
        expect(openAnalyticsRequest.value, isNull);
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Nov 2026'),
          ),
          findsOneWidget,
        );
        expect(
          tester.widget<BarChart>(find.byType(BarChart)).data.barGroups,
          hasLength(1),
        );
        expect(find.text('Category 11'), findsOneWidget);
        expect(find.text('Category 10'), findsNothing);
        expect(find.text('Category 12'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          tester.widget<AnalyticsPage>(find.byType(AnalyticsPage)).reportMonth,
          isNull,
        );
        expect(
          tester.widget<BarChart>(find.byType(BarChart)).data.barGroups,
          hasLength(6),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
