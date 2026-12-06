import 'package:ems_app/features/attendance/screens/attendance_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Widget buildTile({
    required Map req,
    bool isAdmin = false,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: CorrectionRequestTile(
            req: req,
            isAdmin: isAdmin,
            onAction: null,
          ),
        ),
      ),
    );
  }

  testWidgets(
      'CorrectionRequestTile displays full target date and limit badge without overflow on narrow mobile (360px)',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildTile(
        req: {
          'id': 1,
          'status': 'approved',
          'employee_name': 'Anish Tiwari',
          'employee_email': 'flutter.dev@omwaytechnologies.com',
          'requested_date': '2083-08-15',
          'requested_check_in': '09:30:00',
          'requested_check_out': '17:30:00',
          'reason': 'attendance correction (testing)',
          'exceeds_monthly_limit': true,
          'monthly_correction_count': 3,
          'max_free_corrections': 2,
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final targetDateFinder = find.text('Target Date: 2083-08-15');
    expect(targetDateFinder, findsOneWidget);

    final targetDateRender =
        tester.renderObject<RenderParagraph>(targetDateFinder);
    expect(targetDateRender.didExceedMaxLines, isFalse);

    final limitTextFinder = find.text('3 corrections this month (Limit: 2)');
    expect(limitTextFinder, findsOneWidget);

    final badgeContainerFinder = find.ancestor(
      of: limitTextFinder,
      matching: find.byType(Container),
    ).first;
    final badgeRect = tester.getRect(badgeContainerFinder);
    final limitTextRect = tester.getRect(limitTextFinder);
    final cardRect = tester.getRect(find.byType(CorrectionRequestTile));

    expect(limitTextRect.left, greaterThanOrEqualTo(badgeRect.left));
    expect(limitTextRect.right, lessThanOrEqualTo(badgeRect.right));
    expect(limitTextRect.top, greaterThanOrEqualTo(badgeRect.top));
    expect(limitTextRect.bottom, lessThanOrEqualTo(badgeRect.bottom));
    expect(badgeRect.right, lessThanOrEqualTo(cardRect.right));
  });

  testWidgets(
      'CorrectionRequestTile wraps limit badge safely on ultra-compact mobile (320px)',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildTile(
        req: {
          'id': 2,
          'status': 'pending',
          'employee_name': 'Anish Tiwari',
          'employee_email': 'flutter.dev@omwaytechnologies.com',
          'requested_date': '2083-08-15',
          'requested_check_in': '09:30:00',
          'requested_check_out': '17:00:00',
          'reason': 'attendance correction',
          'exceeds_monthly_limit': true,
          'monthly_correction_count': 3,
          'max_free_corrections': 2,
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final limitTextFinder = find.text('3 corrections this month (Limit: 2)');
    expect(limitTextFinder, findsOneWidget);

    final badgeContainerFinder = find.ancestor(
      of: limitTextFinder,
      matching: find.byType(Container),
    ).first;
    final badgeRect = tester.getRect(badgeContainerFinder);
    final limitTextRect = tester.getRect(limitTextFinder);

    expect(limitTextRect.left, greaterThanOrEqualTo(badgeRect.left));
    expect(limitTextRect.right, lessThanOrEqualTo(badgeRect.right));
    expect(limitTextRect.bottom, lessThanOrEqualTo(badgeRect.bottom));
  });

  testWidgets(
      'CorrectionRequestTile displays admin non-exceeded monthly quota label cleanly',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildTile(
        isAdmin: true,
        req: {
          'id': 3,
          'status': 'pending',
          'employee_name': 'Anish Tiwari',
          'requested_date': '2083-08-15',
          'reason': 'Forgot check-in',
          'exceeds_monthly_limit': false,
          'monthly_correction_count': 1,
          'max_free_corrections': 2,
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Target Date: 2083-08-15'), findsOneWidget);
    expect(find.text('1/2 this month'), findsOneWidget);
  });
}
