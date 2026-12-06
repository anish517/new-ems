import 'package:ems_app/features/salary/screens/salary_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nepali_utils/nepali_utils.dart';

void main() {
  final sampleEmployees = [
    {
      'id': 10,
      'user': {'first_name': 'Anish', 'last_name': 'Tiwari'},
    },
  ];

  final sampleSalaries = [
    {
      'id': 1,
      'employee': 10,
      'basic_salary': 30000,
    },
  ];

  final sampleFiscalYears = [
    {'id': 1, 'title': '2082/83'},
    {'id': 2, 'title': '2083/84'},
  ];

  Widget buildSheet({
    required NepaliDateTime today,
    int? initialYear,
    int? initialMonth,
    Future<Map<String, dynamic>> Function(int, String, Map<String, String>)?
        fetchNetSalary,
    Future<void> Function(Map<String, dynamic>)? submitSalary,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: CreateSalarySheet(
          salaries: sampleSalaries,
          employees: sampleEmployees,
          onCreated: () {},
          currentDateOverride: today,
          initialYear: initialYear,
          initialMonth: initialMonth,
          initialFiscalYears: sampleFiscalYears,
          fetchNetSalary: fetchNetSalary,
          submitSalary: submitSalary,
        ),
      ),
    );
  }

  testWidgets(
      'Payroll month dropdown excludes future months and shows incomplete-month warning for mid-month Kartik',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // Today = Kartik 15, 2083 (month 7)
    await tester.pumpWidget(
      buildSheet(
        today: NepaliDateTime(2083, 7, 15),
        // Even if global date was set to Mangsir (month 8), sheet clamps to Kartik (month 7)
        initialYear: 2083,
        initialMonth: 8,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Kartik'), findsOneWidget);
    expect(find.byKey(const Key('incomplete_month_warning')), findsOneWidget);
    expect(
      find.textContaining('Kartik 2083 has not ended yet'),
      findsOneWidget,
    );

    // Open month dropdown and verify Mangsir (future) is NOT listed
    await tester.tap(find.byKey(const Key('payroll_month_dropdown')));
    await tester.pumpAndSettle();

    expect(find.text('Ashwin').last, findsOneWidget);
    expect(find.text('Mangsir'), findsNothing);
    expect(find.text('Poush'), findsNothing);

    // Select past month (Ashwin, month 6) -> warning disappears and date becomes last day of Ashwin
    await tester.tap(find.text('Ashwin').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('incomplete_month_warning')), findsNothing);
    final ashwinLastDay = NepaliDateTime(2083, 6).totalDays;
    expect(
      find.textContaining(
          'Recorded Date: 2083-06-${ashwinLastDay.toString().padLeft(2, '0')}'),
      findsOneWidget,
    );
  });

  testWidgets(
      'Already-issued flag shows error banner and disables Issue Salary Payment button',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    String? requestedDate;
    await tester.pumpWidget(
      buildSheet(
        today: NepaliDateTime(2083, 9, 3), // Poush 3, 2083
        initialYear: 2083,
        initialMonth: 8, // Mangsir 2083 (completed past month)
        fetchNetSalary: (salaryId, date, overrides) async {
          requestedDate = date;
          return {
            'net_salary': 30000.0,
            'holidays': 4,
            'no_of_days_present': 25,
            'paid_leaves': 0,
            'unpaid_leaves': 0,
            'half_leaves': 0,
            'tds': 300.0,
            'ssf': 0.0,
            'epf': 0.0,
            'is_month_completed': true,
            'already_issued': true,
          };
        },
      ),
    );
    await tester.pumpAndSettle();

    // Select Employee
    await tester.tap(find.byType(DropdownButtonFormField<int>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anish Tiwari (Base: 30000)').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final mangsirLastDay = NepaliDateTime(2083, 8).totalDays;
    expect(
      requestedDate,
      '2083-08-${mangsirLastDay.toString().padLeft(2, '0')}',
    );
    expect(find.byKey(const Key('already_issued_banner')), findsOneWidget);
    expect(find.byKey(const Key('incomplete_month_warning')), findsNothing);

    final submitBtn = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Issue Salary Payment'),
    );
    expect(submitBtn.onPressed, isNull);
  });
}
