import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:iconsax/iconsax.dart';
import 'package:nepali_utils/nepali_utils.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/services/api_service.dart';
import '../../../core/constants/app_constants.dart';
import '../../../shared/widgets/common_widgets.dart';
import '../../auth/providers/auth_provider.dart';
import '../../notifications/providers/notification_provider.dart';
import '../../../core/providers/date_provider.dart';
import '../../../core/providers/settings_provider.dart';
import 'employee_mobile_dashboard.dart';

class EmployeeDashboard extends StatelessWidget {
  const EmployeeDashboard({super.key});

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      return const _WebEmployeeDashboard();
    }
    return const EmployeeMobileDashboard();
  }
}

class _WebEmployeeDashboard extends ConsumerStatefulWidget {
  const _WebEmployeeDashboard();

  @override
  ConsumerState<_WebEmployeeDashboard> createState() =>
      _WebEmployeeDashboardState();
}

class _WebEmployeeDashboardState extends ConsumerState<_WebEmployeeDashboard> {
  Map<String, dynamic>? _attendanceData;
  Map<String, dynamic>? _todayStatus;
  String _remoteStatus = 'inactive';
  String? _remoteFromDate;
  String? _remoteToDate;
  double _paidLeaveRemaining = 0.0;
  int _pendingLeaveCount = 0;
  List<Map<String, dynamic>> _tasks = [];
  List<Map<String, dynamic>> _notices = [];
  bool _isLoading = true;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<Response<dynamic>> _safeGet(String path) {
    return ApiService().get(path).catchError(
          (_) => Response<dynamic>(
            requestOptions: RequestOptions(path: path),
            data: null,
          ),
        );
  }

  List<Map<String, dynamic>> _extractList(dynamic raw) {
    final List<dynamic> items;
    if (raw is List) {
      items = raw;
    } else if (raw is Map && raw['results'] is List) {
      items = raw['results'] as List;
    } else {
      return [];
    }
    return items
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> _loadData() async {
    if (mounted && !_isLoading) {
      setState(() => _isRefreshing = true);
    }
    try {
      final user = ref.read(currentUserProvider);
      final selectedPeriod = ref.read(nepaliDateProvider);
      final leaveYear = selectedPeriod.year;
      final leaveMonth = selectedPeriod.month ?? NepaliDateTime.now().month;
      final empId = user?.employeeId;

      final futures = <Future<Response<dynamic>>>[
        empId != null
            ? _safeGet('${AppConstants.attendanceBase}/total-working-hour/$empId/')
            : Future.value(Response<dynamic>(
                requestOptions: RequestOptions(path: ''),
                data: null,
              )),
        _safeGet('${AppConstants.attendanceBase}/remote-work-permission/me/'),
        _safeGet('${AppConstants.attendanceBase}/today-status/'),
        empId != null
            ? _safeGet(
                '${AppConstants.leaveBase}/leave-balance/$empId/?nepali_year=$leaveYear&nepali_month=$leaveMonth',
              )
            : Future.value(Response<dynamic>(
                requestOptions: RequestOptions(path: ''),
                data: null,
              )),
        _safeGet('${AppConstants.leaveBase}/leave-requests/'),
        _safeGet('${AppConstants.taskBase}/tasks/'),
        _safeGet(AppConstants.noticesEndpoint),
      ];

      final results = await Future.wait(futures);

      if (!mounted) return;

      final attendanceMap = results[0].data is Map
          ? Map<String, dynamic>.from(results[0].data as Map)
          : null;
      final remoteData =
          results[1].data is Map ? results[1].data as Map : const {};
      final todayMap = results[2].data is Map
          ? Map<String, dynamic>.from(results[2].data as Map)
          : null;
      final balanceMap =
          results[3].data is Map ? results[3].data as Map : const {};
      final leaveRequests = _extractList(results[4].data);
      final tasks = _extractList(results[5].data);
      final notices = _extractList(results[6].data);

      // Match leave_screen.dart balance calculation
      final myBalances = (balanceMap['leave_balances'] as List?) ?? [];
      double paidRemaining = 0.0;
      for (final lb in myBalances) {
        if (lb is! Map) continue;
        final typeName =
            lb['leave_type']?['name']?.toString().toLowerCase() ?? '';
        if (!typeName.contains('unpaid')) {
          final quota = (lb['quota'] as num? ?? 0).toDouble();
          final taken = (lb['leaves_taken'] as num? ?? 0).toDouble();
          final availThisMonth =
              (lb['available_this_month'] as num?)?.toDouble() ??
                  (quota - taken);
          paidRemaining += availThisMonth;
        }
      }
      final pendingRequests = leaveRequests
          .where((r) => r['is_approved'] != true && r['is_reviewed'] != true)
          .toList();
      final pendingPaidDays = pendingRequests
          .where((r) => r['is_paid'] == true)
          .fold<double>(
            0.0,
            (sum, r) => sum + ((r['no_days'] as num?)?.toDouble() ?? 0.0),
          );
      paidRemaining = (paidRemaining - pendingPaidDays).clamp(0.0, 999.0);

      setState(() {
        _attendanceData = attendanceMap;
        _todayStatus = todayMap;
        _remoteStatus = (remoteData['remote_status'] ??
                (remoteData['has_remote_permission'] == true
                    ? 'active'
                    : 'inactive'))
            .toString();
        _remoteFromDate = remoteData['from_date']?.toString();
        _remoteToDate = remoteData['to_date']?.toString();
        _paidLeaveRemaining = paidRemaining;
        _pendingLeaveCount = pendingRequests.length;
        _tasks = tasks;
        _notices = notices.take(3).toList();
        _isLoading = false;
        _isRefreshing = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
        });
      }
    }
  }

  static const _nepaliMonths = [
    '',
    'Baishakh',
    'Jestha',
    'Ashadh',
    'Shrawan',
    'Bhadra',
    'Ashwin',
    'Kartik',
    'Mangsir',
    'Poush',
    'Magh',
    'Falgun',
    'Chaitra',
  ];

  String _formatNepaliHeaderDate(NepaliDateTime d) {
    const weekdays = [
      'Sunday',
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
    ];
    final wName = weekdays[(d.weekday - 1).clamp(0, 6)];
    final mName = _nepaliMonths[d.month.clamp(1, 12)];
    return '$wName, ${d.day.toString().padLeft(2, '0')} $mName, ${d.year}';
  }

  String _formatSelectedPeriodLabel(NepaliDateState period) {
    if (period.month != null) {
      final mName = _nepaliMonths[period.month!.clamp(1, 12)];
      return '$mName ${period.year}';
    }
    return 'FY ${period.year}';
  }

  String _getGreeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good Morning';
    if (h < 17) return 'Good Afternoon';
    return 'Good Evening';
  }

  IconData _getGreetingIcon() {
    final h = DateTime.now().hour;
    if (h < 12) return Iconsax.sun_1;
    if (h < 17) return Iconsax.sun;
    return Iconsax.moon;
  }

  double _toDouble(dynamic val) {
    if (val is num) return val.toDouble();
    return double.tryParse(val?.toString() ?? '') ?? 0.0;
  }

  int _toInt(dynamic val) {
    if (val is int) return val;
    if (val is num) return val.toInt();
    return int.tryParse(val?.toString() ?? '') ?? 0;
  }

  String _fmtHoursNum(double val) {
    if ((val - val.roundToDouble()).abs() < 0.05) {
      return val.round().toString();
    }
    return val.toStringAsFixed(1);
  }

  String _fmtLeaveDays(double val) {
    if ((val - val.roundToDouble()).abs() < 0.05) {
      return val.round().toString();
    }
    return val.toStringAsFixed(1);
  }

  String _formatTime12h(String? raw, {String fallback = ''}) {
    if (raw == null || raw.trim().isEmpty) return fallback;
    final clean = raw.trim().split('.').first;
    final parts = clean.split(':');
    if (parts.length < 2) return clean;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return clean;
    final period = hour >= 12 ? 'PM' : 'AM';
    final h12 = hour % 12 == 0 ? 12 : hour % 12;
    return '$h12:${minute.toString().padLeft(2, '0')} $period';
  }

  String _formatDurationHM(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    return '${h}h ${m.toString().padLeft(2, '0')}m';
  }

  String _stripHtml(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return raw
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  String _formatNoticeDate(dynamic rawDate, dynamic fallbackCreated) {
    final str = (rawDate ?? fallbackCreated ?? '').toString().trim();
    if (str.isEmpty || str == 'null') return '';
    try {
      final datePart = str.split('T').first.split(' ').first;
      final parts = datePart.split('-');
      if (parts.length == 3) {
        final y = int.parse(parts[0]);
        final m = int.parse(parts[1]);
        final d = int.parse(parts[2]);
        if (y > 2050) {
          final nd = NepaliDateTime(y, m, d);
          return '${nd.day.toString().padLeft(2, '0')} ${_nepaliMonths[nd.month.clamp(1, 12)]} ${nd.year}';
        }
        final nd = DateTime(y, m, d).toNepaliDateTime();
        return '${nd.day.toString().padLeft(2, '0')} ${_nepaliMonths[nd.month.clamp(1, 12)]} ${nd.year}';
      }
    } catch (_) {}
    return str.split('T').first;
  }

  List<Map<String, dynamic>> _sortedActiveTasks() {
    const priorityRank = {'high': 0, 'urgent': 0, 'medium': 1, 'low': 2};
    final active = _tasks.where((t) {
      final s = (t['status'] ?? 'to-do').toString().toLowerCase();
      return s != 'done' && s != 'completed';
    }).toList();
    active.sort((a, b) {
      final sa = (a['status'] ?? '').toString().toLowerCase();
      final sb = (b['status'] ?? '').toString().toLowerCase();
      final aInProg = sa == 'in-progress' ? 0 : 1;
      final bInProg = sb == 'in-progress' ? 0 : 1;
      if (aInProg != bInProg) return aInProg.compareTo(bInProg);
      final pa = priorityRank[(a['priority'] ?? 'low').toString().toLowerCase()] ?? 2;
      final pb = priorityRank[(b['priority'] ?? 'low').toString().toLowerCase()] ?? 2;
      return pa.compareTo(pb);
    });
    return active;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(nepaliDateProvider, (_, __) => _loadData());
    final user = ref.watch(currentUserProvider);
    final unreadCount = ref.watch(unreadCountProvider);
    final selectedPeriod = ref.watch(nepaliDateProvider);
    final orgSettings = ref.watch(orgSettingsProvider);
    final nowNepali = NepaliDateTime.now();

    // Derived attendance & shift metrics
    final totalHours = _toDouble(_attendanceData?['total_working_hour']);
    final daysPresent = _toInt(_attendanceData?['total_no_of_days_present']);
    final rawRemaining = _toDouble(_attendanceData?['remaining_working_hour']);
    final remainingHours = rawRemaining > 0 ? rawRemaining : 0.0;
    final overtimeExtraHours = rawRemaining < 0 ? -rawRemaining : 0.0;
    final expectedHours = (totalHours + rawRemaining).clamp(0.0, 9999.0);
    final progress =
        expectedHours > 0 ? (totalHours / expectedHours).clamp(0.0, 1.0) : 0.0;

    final isCheckedIn = _todayStatus?['is_checked_in'] == true;
    final hasCheckedOutToday = _todayStatus?['has_checked_out_today'] == true;
    final checkInTimeRaw = _todayStatus?['check_in_time']?.toString();
    final elapsedSeconds = _toInt(_todayStatus?['elapsed_seconds_today']);
    final completedSeconds = _toInt(_todayStatus?['completed_seconds_today']);
    final todayBreakMinutes = _toInt(_todayStatus?['today_break_minutes']);
    final activeActivity = _todayStatus?['active_activity'] is Map
        ? Map<String, dynamic>.from(_todayStatus!['active_activity'] as Map)
        : null;
    final checkoutMode =
        (_todayStatus?['checkout_mode'] ?? orgSettings.checkoutMode).toString();
    final shiftStart = _formatTime12h(
      _todayStatus?['check_in_time_window']?.toString() ??
          orgSettings.checkInTime,
      fallback: '9:30 AM',
    );
    final shiftEnd = _formatTime12h(
      _todayStatus?['check_out_time_window']?.toString() ??
          orgSettings.checkOutTime,
      fallback: '5:00 PM',
    );

    // Derived task metrics
    final activeTasks = _sortedActiveTasks();
    final inProgressCount = activeTasks
        .where((t) =>
            (t['status'] ?? '').toString().toLowerCase() == 'in-progress')
        .length;
    final doneTaskCount = _tasks.length - activeTasks.length;

    return Scaffold(
      backgroundColor: context.bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isTight = width < 600;
            final isDesktop = width >= 960;
            final isWideKpi = width >= 1024;

            return RefreshIndicator(
              onRefresh: _loadData,
              color: AppColors.primary,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.symmetric(
                  horizontal: isTight ? 14 : 28,
                  vertical: isTight ? 16 : 24,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1400),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ── Section A: Executive Top Header Card ─────────────
                        _buildHeaderCard(
                          context: context,
                          isTight: isTight,
                          width: width,
                          user: user,
                          unreadCount: unreadCount,
                          nowNepali: nowNepali,
                          periodLabel: _formatSelectedPeriodLabel(selectedPeriod),
                          shiftStart: shiftStart,
                          shiftEnd: shiftEnd,
                          checkoutMode: checkoutMode,
                          isCheckedIn: isCheckedIn,
                          activeActivity: activeActivity,
                        ),
                        SizedBox(height: isTight ? 14 : 20),

                        // ── Section B: 4-Column Executive KPI Strip ──────────
                        _buildKpiStrip(
                          context: context,
                          isTight: isTight,
                          isWideKpi: isWideKpi,
                          isCheckedIn: isCheckedIn,
                          hasCheckedOutToday: hasCheckedOutToday,
                          checkInTimeRaw: checkInTimeRaw,
                          elapsedSeconds: elapsedSeconds,
                          completedSeconds: completedSeconds,
                          activeActivity: activeActivity,
                          totalHours: totalHours,
                          daysPresent: daysPresent,
                          remainingHours: remainingHours,
                          activeTaskCount: activeTasks.length,
                          inProgressCount: inProgressCount,
                          doneTaskCount: doneTaskCount,
                        ),
                        SizedBox(height: isTight ? 16 : 22),

                        // ── Section C: 2-Column Enterprise Bento Workspace ───
                        if (isDesktop)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 7,
                                child: Column(
                                  children: [
                                    _buildAttendanceSummaryPanel(
                                      context: context,
                                      periodLabel: _formatSelectedPeriodLabel(
                                          selectedPeriod),
                                      totalHours: totalHours,
                                      expectedHours: expectedHours,
                                      remainingHours: remainingHours,
                                      overtimeExtraHours: overtimeExtraHours,
                                      daysPresent: daysPresent,
                                      progress: progress,
                                      isCheckedIn: isCheckedIn,
                                      todayBreakMinutes: todayBreakMinutes,
                                      activeActivity: activeActivity,
                                      shiftStart: shiftStart,
                                      shiftEnd: shiftEnd,
                                      checkoutMode: checkoutMode,
                                    ),
                                    const SizedBox(height: 20),
                                    _buildActiveTasksPanel(
                                      context: context,
                                      activeTasks: activeTasks,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 22),
                              Expanded(
                                flex: 5,
                                child: Column(
                                  children: [
                                    _buildNoticesPanel(context),
                                    const SizedBox(height: 20),
                                    _buildQuickWorkspacePanel(
                                      context: context,
                                      enablePerformance:
                                          orgSettings.enableDailyPerformance,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        else
                          Column(
                            children: [
                              _buildAttendanceSummaryPanel(
                                context: context,
                                periodLabel:
                                    _formatSelectedPeriodLabel(selectedPeriod),
                                totalHours: totalHours,
                                expectedHours: expectedHours,
                                remainingHours: remainingHours,
                                overtimeExtraHours: overtimeExtraHours,
                                daysPresent: daysPresent,
                                progress: progress,
                                isCheckedIn: isCheckedIn,
                                todayBreakMinutes: todayBreakMinutes,
                                activeActivity: activeActivity,
                                shiftStart: shiftStart,
                                shiftEnd: shiftEnd,
                                checkoutMode: checkoutMode,
                              ),
                              const SizedBox(height: 16),
                              _buildActiveTasksPanel(
                                context: context,
                                activeTasks: activeTasks,
                              ),
                              const SizedBox(height: 16),
                              _buildNoticesPanel(context),
                              const SizedBox(height: 16),
                              _buildQuickWorkspacePanel(
                                context: context,
                                enablePerformance:
                                    orgSettings.enableDailyPerformance,
                              ),
                            ],
                          ),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Section A: Executive Top Header Card
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildHeaderCard({
    required BuildContext context,
    required bool isTight,
    required double width,
    required dynamic user,
    required int unreadCount,
    required NepaliDateTime nowNepali,
    required String periodLabel,
    required String shiftStart,
    required String shiftEnd,
    required String checkoutMode,
    required bool isCheckedIn,
    required Map<String, dynamic>? activeActivity,
  }) {
    final isDark = context.isDark;
    final showHorizontalActions = width >= 720;

    final identityBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_getGreetingIcon(), size: 15, color: AppColors.warning),
                const SizedBox(width: 6),
                Text(
                  _getGreeting(),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: isDark ? 0.2 : 0.08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                periodLabel,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                ),
              ),
            ),
            if (_remoteStatus == 'active' || _remoteStatus == 'scheduled')
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => context.go('/attendance'),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: (_remoteStatus == 'active'
                            ? AppColors.success
                            : AppColors.info)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: (_remoteStatus == 'active'
                              ? AppColors.success
                              : AppColors.info)
                          .withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _remoteStatus == 'active'
                            ? Iconsax.home_wifi
                            : Iconsax.calendar_tick,
                        size: 12,
                        color: _remoteStatus == 'active'
                            ? AppColors.success
                            : AppColors.info,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _remoteStatus == 'active'
                            ? (_remoteToDate != null &&
                                    _remoteToDate!.isNotEmpty
                                ? 'WFH Active • Till $_remoteToDate'
                                : 'WFH Active')
                            : 'WFH Scheduled • ${_remoteFromDate ?? ''} → ${_remoteToDate ?? ''}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _remoteStatus == 'active'
                              ? AppColors.success
                              : AppColors.info,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          user?.fullName ?? 'Employee',
          style: TextStyle(
            fontSize: isTight ? 20 : 24,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
            color: context.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 16,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Iconsax.calendar_1,
                    size: 13.5, color: AppColors.textSecondary),
                const SizedBox(width: 6),
                Text(
                  _formatNepaliHeaderDate(nowNepali),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Iconsax.clock,
                    size: 13.5, color: AppColors.textSecondary),
                const SizedBox(width: 6),
                Text(
                  'Shift $shiftStart – $shiftEnd',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: context.textSecondary,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: context.card,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: context.border),
                  ),
                  child: Text(
                    checkoutMode == 'auto' ? 'Auto Out' : 'Manual Out',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: context.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );

    final primaryActionBtn = ElevatedButton.icon(
      onPressed: () => context.go('/attendance'),
      icon: isCheckedIn
          ? Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            )
          : const Icon(Iconsax.finger_scan, size: 17, color: Colors.white),
      label: Text(
        isCheckedIn
            ? (activeActivity != null
                ? 'On Activity • Manage'
                : 'Checked In • Manage')
            : 'Clock In / Out',
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: isCheckedIn ? AppColors.success : AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 42),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );

    final refreshBtn = IconButton(
      tooltip: 'Refresh dashboard',
      onPressed: _isRefreshing ? null : _loadData,
      icon: _isRefreshing
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.primary,
              ),
            )
          : Icon(Iconsax.refresh, size: 18, color: context.textSecondary),
      style: IconButton.styleFrom(
        backgroundColor: context.card,
        padding: const EdgeInsets.all(10),
        minimumSize: const Size(40, 40),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: context.border),
        ),
      ),
    );

    final avatarBtn = GestureDetector(
      onTap: () => context.go('/profile'),
      child: Tooltip(
        message: 'My Profile',
        child: Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.45),
              width: 1.5,
            ),
          ),
          child: CircleAvatar(
            radius: 18,
            backgroundColor: AppColors.primary.withValues(alpha: 0.12),
            backgroundImage: user?.profilePicture != null
                ? NetworkImage(user!.profilePicture!)
                : null,
            child: user?.profilePicture == null
                ? Text(
                    user?.firstName.isNotEmpty == true
                        ? user!.firstName[0].toUpperCase()
                        : 'E',
                    style: const TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  )
                : null,
          ),
        ),
      ),
    );

    final notifBtn = Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          icon: Icon(Iconsax.notification, size: 18, color: context.textSecondary),
          tooltip: 'Notifications',
          onPressed: () => context.go('/notifications'),
          style: IconButton.styleFrom(
            backgroundColor: context.card,
            padding: const EdgeInsets.all(10),
            minimumSize: const Size(40, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: context.border),
            ),
          ),
        ),
        if (unreadCount > 0)
          Positioned(
            top: -3,
            right: -3,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.error,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: context.surface, width: 1.5),
              ),
              constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
              child: Center(
                child: Text(
                  unreadCount > 99 ? '99+' : '$unreadCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: isTight ? 16 : 24,
        vertical: isTight ? 16 : 20,
      ),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.03),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: showHorizontalActions
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: identityBlock),
                const SizedBox(width: 16),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    primaryActionBtn,
                    const SizedBox(width: 10),
                    refreshBtn,
                    const SizedBox(width: 8),
                    const ThemeToggleBtn(),
                    const SizedBox(width: 8),
                    notifBtn,
                    const SizedBox(width: 10),
                    avatarBtn,
                  ],
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: identityBlock),
                    const SizedBox(width: 10),
                    avatarBtn,
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(child: primaryActionBtn),
                    const SizedBox(width: 8),
                    refreshBtn,
                    if (!isTight) ...[
                      const SizedBox(width: 8),
                      notifBtn,
                    ],
                  ],
                ),
              ],
            ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Section B: 4-Column Executive KPI Strip
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildKpiStrip({
    required BuildContext context,
    required bool isTight,
    required bool isWideKpi,
    required bool isCheckedIn,
    required bool hasCheckedOutToday,
    required String? checkInTimeRaw,
    required int elapsedSeconds,
    required int completedSeconds,
    required Map<String, dynamic>? activeActivity,
    required double totalHours,
    required int daysPresent,
    required double remainingHours,
    required int activeTaskCount,
    required int inProgressCount,
    required int doneTaskCount,
  }) {
    final String todayValue;
    final String todaySub;
    final Color todayColor;
    final IconData todayIcon;

    if (isCheckedIn) {
      todayValue = 'Checked In';
      todayColor = AppColors.success;
      todayIcon = Iconsax.tick_circle;
      if (activeActivity != null) {
        final catLabel =
            (activeActivity['category_display'] ?? activeActivity['category'] ?? 'Activity')
                .toString();
        todaySub = 'Active: $catLabel • ${_formatDurationHM(elapsedSeconds)}';
      } else {
        final inLabel = _formatTime12h(checkInTimeRaw, fallback: '');
        todaySub = inLabel.isNotEmpty
            ? 'In at $inLabel • ${_formatDurationHM(elapsedSeconds)}'
            : 'Worked ${_formatDurationHM(elapsedSeconds)} today';
      }
    } else if (hasCheckedOutToday) {
      todayValue = 'Completed';
      todayColor = AppColors.primary;
      todayIcon = Iconsax.verify;
      todaySub = 'Worked ${_formatDurationHM(completedSeconds)} today';
    } else {
      todayValue = 'Not Clocked In';
      todayColor = AppColors.warning;
      todayIcon = Iconsax.clock;
      todaySub = 'Tap to clock in for today';
    }

    final cards = [
      _KpiMetricCard(
        label: "Today's Status",
        value: todayValue,
        subtitle: todaySub,
        icon: todayIcon,
        color: todayColor,
        isLoading: _isLoading,
        compact: isTight,
        onTap: () => context.go('/attendance'),
      ),
      _KpiMetricCard(
        label: 'Monthly Hours',
        value: '${_fmtHoursNum(totalHours)} hrs',
        subtitle:
            '$daysPresent ${daysPresent == 1 ? 'day' : 'days'} present • ${_fmtHoursNum(remainingHours)}h left',
        icon: Iconsax.timer_1,
        color: AppColors.primary,
        isLoading: _isLoading,
        compact: isTight,
        onTap: () => context.go('/attendance'),
      ),
      _KpiMetricCard(
        label: 'Paid Leave Left',
        value: '${_fmtLeaveDays(_paidLeaveRemaining)}d',
        subtitle: _pendingLeaveCount > 0
            ? '$_pendingLeaveCount pending ${_pendingLeaveCount == 1 ? 'request' : 'requests'}'
            : 'No pending requests',
        icon: Iconsax.calendar_remove,
        color: AppColors.warning,
        isLoading: _isLoading,
        compact: isTight,
        onTap: () => context.go('/leave'),
      ),
      _KpiMetricCard(
        label: 'Active Tasks',
        value: '$activeTaskCount',
        subtitle: '$inProgressCount in progress • $doneTaskCount done',
        icon: Iconsax.task_square,
        color: AppColors.accent,
        isLoading: _isLoading,
        compact: isTight,
        onTap: () => context.go('/tasks'),
      ),
    ];

    if (isWideKpi) {
      return Row(
        children: [
          for (int i = 0; i < cards.length; i++) ...[
            Expanded(child: cards[i]),
            if (i < cards.length - 1) const SizedBox(width: 16),
          ],
        ],
      );
    }

    final gap = isTight ? 10.0 : 14.0;
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: cards[0]),
            SizedBox(width: gap),
            Expanded(child: cards[1]),
          ],
        ),
        SizedBox(height: gap),
        Row(
          children: [
            Expanded(child: cards[2]),
            SizedBox(width: gap),
            Expanded(child: cards[3]),
          ],
        ),
      ],
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Section C (Left 1): Monthly Attendance & Work Summary Panel
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildAttendanceSummaryPanel({
    required BuildContext context,
    required String periodLabel,
    required double totalHours,
    required double expectedHours,
    required double remainingHours,
    required double overtimeExtraHours,
    required int daysPresent,
    required double progress,
    required bool isCheckedIn,
    required int todayBreakMinutes,
    required Map<String, dynamic>? activeActivity,
    required String shiftStart,
    required String shiftEnd,
    required String checkoutMode,
  }) {
    final isDark = context.isDark;
    final pct = (progress * 100).round();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.03),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Iconsax.chart_21,
                    color: AppColors.primary, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Monthly Attendance Progress',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Recorded working hours for $periodLabel',
                      style: TextStyle(
                        fontSize: 12,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () => context.go('/attendance'),
                icon: const Text(
                  'View Logs',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                label: const Icon(Iconsax.arrow_right_3, size: 14),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // Progress Figure + Percentage Pill
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.primary,
                ),
              ),
            )
          else ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '${_fmtHoursNum(totalHours)} hrs',
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.8,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    expectedHours > 0
                        ? 'of ${_fmtHoursNum(expectedHours)} hrs monthly target'
                        : 'logged this period',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: context.textSecondary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: (pct >= 100 ? AppColors.success : AppColors.primary)
                        .withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '$pct%',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: pct >= 100 ? AppColors.success : AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Sleek Gradient Progress Track
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: Container(
                height: 10,
                width: double.infinity,
                color: context.card,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: progress,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      gradient: const LinearGradient(
                        colors: [AppColors.primary, AppColors.accent],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),

            // 3 Mini Metric Strip
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.border),
              ),
              child: LayoutBuilder(
                builder: (context, stripConstraints) {
                  final stackStrip = stripConstraints.maxWidth < 430;
                  final items = [
                    _SummaryStatCell(
                      icon: Iconsax.user_tick,
                      color: AppColors.success,
                      label: 'Days Present',
                      value: '$daysPresent ${daysPresent == 1 ? 'day' : 'days'}',
                    ),
                    _SummaryStatCell(
                      icon: Iconsax.timer_pause,
                      color: overtimeExtraHours > 0
                          ? AppColors.success
                          : AppColors.primary,
                      label: overtimeExtraHours > 0
                          ? 'Over Target'
                          : 'Remaining Hours',
                      value: overtimeExtraHours > 0
                          ? '+${_fmtHoursNum(overtimeExtraHours)} hrs'
                          : '${_fmtHoursNum(remainingHours)} hrs',
                    ),
                    _SummaryStatCell(
                      icon: activeActivity != null
                          ? Iconsax.coffee
                          : Iconsax.clock,
                      color: activeActivity != null
                          ? AppColors.warning
                          : AppColors.accent,
                      label: (isCheckedIn || todayBreakMinutes > 0)
                          ? "Today's Breaks"
                          : 'Shift Window',
                      value: (isCheckedIn || todayBreakMinutes > 0)
                          ? '${todayBreakMinutes}m logged'
                          : '$shiftStart – $shiftEnd',
                    ),
                  ];

                  if (stackStrip) {
                    return Column(
                      children: [
                        for (int i = 0; i < items.length; i++) ...[
                          items[i],
                          if (i < items.length - 1)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Divider(height: 1, color: context.border),
                            ),
                        ],
                      ],
                    );
                  }

                  return IntrinsicHeight(
                    child: Row(
                      children: [
                        Expanded(child: items[0]),
                        VerticalDivider(
                            width: 24, thickness: 1, color: context.border),
                        Expanded(child: items[1]),
                        VerticalDivider(
                            width: 24, thickness: 1, color: context.border),
                        Expanded(child: items[2]),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),

            // Dynamic Shift Policy Footer Strip
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: isDark ? 0.1 : 0.04),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.15),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Iconsax.info_circle,
                      size: 16, color: AppColors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Standard shift is $shiftStart – $shiftEnd (${checkoutMode == 'auto' ? 'auto check-out enabled' : 'manual check-out'}). Saturday is a weekly holiday.',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: context.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Section C (Left 2): My Active Tasks Panel
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildActiveTasksPanel({
    required BuildContext context,
    required List<Map<String, dynamic>> activeTasks,
  }) {
    final isDark = context.isDark;
    final visibleTasks = activeTasks.take(4).toList();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.03),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: const Color(0xFF2563EB).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Iconsax.task_square,
                    color: Color(0xFF2563EB), size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'My Active Tasks',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: context.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: context.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: context.border),
                      ),
                      child: Text(
                        '${activeTasks.length}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: context.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () => context.go('/tasks'),
                icon: const Text(
                  'Open Board',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                label: const Icon(Iconsax.arrow_right_3, size: 14),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.primary,
                ),
              ),
            )
          else if (visibleTasks.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Iconsax.tick_circle,
                        color: AppColors.success, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'All caught up',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: context.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'No pending or in-progress tasks right now.',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton(
                    onPressed: () => context.go('/tasks'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      minimumSize: const Size(0, 36),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text('View Tasks',
                        style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            )
          else
            Column(
              children: [
                for (int i = 0; i < visibleTasks.length; i++) ...[
                  _buildTaskRow(context, visibleTasks[i]),
                  if (i < visibleTasks.length - 1) const SizedBox(height: 10),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildTaskRow(BuildContext context, Map<String, dynamic> task) {
    final title = (task['title'] ?? 'Untitled Task').toString();
    final status = (task['status'] ?? 'to-do').toString().toLowerCase();
    final priority = (task['priority'] ?? 'low').toString().toLowerCase();
    final isInProgress = status == 'in-progress';
    final proj = task['project'];
    final projectName = proj is Map
        ? (proj['name'] ?? proj['title'] ?? '').toString()
        : (task['is_personal'] == true ? 'Personal' : '');
    final dueDate = _formatNoticeDate(task['planned_end_date'], null);

    final Color priorityColor = priority == 'high' || priority == 'urgent'
        ? AppColors.error
        : priority == 'medium'
            ? AppColors.warning
            : AppColors.success;

    final Color statusColor =
        isInProgress ? AppColors.warning : AppColors.primary;
    final String statusLabel = isInProgress ? 'In Progress' : 'To Do';

    return _HoverSurface(
      borderRadius: 14,
      accentColor: statusColor,
      backgroundColor: context.card,
      onTap: () => context.go('/tasks'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 32,
            decoration: BoxDecoration(
              color: priorityColor,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    if (projectName.isNotEmpty) ...[
                      Flexible(
                        child: Text(
                          projectName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: context.textSecondary,
                          ),
                        ),
                      ),
                      if (dueDate.isNotEmpty)
                        Text(
                          ' • ',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: context.textSecondary,
                          ),
                        ),
                    ],
                    if (dueDate.isNotEmpty)
                      Text(
                        'Due $dueDate',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: context.textSecondary,
                        ),
                      )
                    else if (projectName.isEmpty)
                      Text(
                        '${priority[0].toUpperCase()}${priority.substring(1)} priority',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: context.textSecondary,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              statusLabel,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: statusColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Section C (Right 1): Company Notices Panel
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildNoticesPanel(BuildContext context) {
    final isDark = context.isDark;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.03),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: const Color(0xFF0284C7).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Iconsax.message_text,
                    color: Color(0xFF0284C7), size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Company Notices',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: context.textPrimary,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => context.go('/noticeboard'),
                icon: const Text(
                  'View All',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                label: const Icon(Iconsax.arrow_right_3, size: 14),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.primary,
                ),
              ),
            )
          else if (_notices.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Icon(Iconsax.notification_1,
                      size: 18, color: context.textSecondary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'No company announcements published yet.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: context.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Column(
              children: [
                for (int i = 0; i < _notices.length; i++) ...[
                  _buildNoticeRow(context, _notices[i]),
                  if (i < _notices.length - 1)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Divider(height: 1, color: context.border),
                    ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildNoticeRow(BuildContext context, Map<String, dynamic> notice) {
    final title = (notice['title'] ?? 'Announcement').toString();
    final desc = _stripHtml(
      (notice['description'] ?? notice['content'] ?? '').toString(),
    );
    final dateLabel = _formatNoticeDate(notice['date'], notice['created_at']);

    return InkWell(
      onTap: () => context.go('/noticeboard'),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 5),
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFF0284C7),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: context.textPrimary,
                          ),
                        ),
                      ),
                      if (dateLabel.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          dateLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: context.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (desc.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      desc,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Section C (Right 2): Quick Workspace Directory Panel
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildQuickWorkspacePanel({
    required BuildContext context,
    required bool enablePerformance,
  }) {
    final isDark = context.isDark;
    final items = <_WorkspaceShortcut>[
      const _WorkspaceShortcut(
        label: 'Attendance',
        hint: 'GPS & check-in',
        icon: Iconsax.clock,
        color: Color(0xFF10B981),
        route: '/attendance',
      ),
      const _WorkspaceShortcut(
        label: 'Apply Leave',
        hint: 'Requests & balance',
        icon: Iconsax.calendar_remove,
        color: Color(0xFFF59E0B),
        route: '/leave',
      ),
      const _WorkspaceShortcut(
        label: 'Projects',
        hint: 'Milestones & teams',
        icon: Iconsax.folder_open,
        color: Color(0xFF7C3AED),
        route: '/projects',
      ),
      const _WorkspaceShortcut(
        label: 'Payslips',
        hint: 'Monthly payroll',
        icon: Iconsax.wallet_3,
        color: Color(0xFF14B8A6),
        route: '/salary',
      ),
      const _WorkspaceShortcut(
        label: 'Nepali Calendar',
        hint: 'Dates & holidays',
        icon: Iconsax.calendar,
        color: Color(0xFF0891B2),
        route: '/calendar',
      ),
      const _WorkspaceShortcut(
        label: 'Company Policy',
        hint: 'Guidelines & code',
        icon: Iconsax.document_text,
        color: Color(0xFF6366F1),
        route: '/policy',
      ),
      if (enablePerformance)
        const _WorkspaceShortcut(
          label: 'Performance',
          hint: 'Scores & reviews',
          icon: Iconsax.star1,
          color: Color(0xFFD97706),
          route: '/performance',
        ),
      const _WorkspaceShortcut(
        label: 'Feedback',
        hint: 'Inquiries & support',
        icon: Iconsax.message_question,
        color: Color(0xFFDB2777),
        route: '/feedback',
      ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.03),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Quick Workspace',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: context.textPrimary,
                ),
              ),
              Text(
                'Jump to any module',
                style: TextStyle(
                  fontSize: 11.5,
                  color: context.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, gridConstraints) {
              final singleCol = gridConstraints.maxWidth < 340;
              if (singleCol) {
                return Column(
                  children: [
                    for (int i = 0; i < items.length; i++) ...[
                      _WorkspaceTile(
                        item: items[i],
                        onTap: () => context.go(items[i].route),
                      ),
                      if (i < items.length - 1) const SizedBox(height: 10),
                    ],
                  ],
                );
              }

              final rows = <Widget>[];
              for (int i = 0; i < items.length; i += 2) {
                final first = items[i];
                final hasSecond = i + 1 < items.length;
                rows.add(
                  Row(
                    children: [
                      Expanded(
                        child: _WorkspaceTile(
                          item: first,
                          onTap: () => context.go(first.route),
                        ),
                      ),
                      if (hasSecond) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: _WorkspaceTile(
                            item: items[i + 1],
                            onTap: () => context.go(items[i + 1].route),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
                if (i + 2 < items.length) {
                  rows.add(const SizedBox(height: 10));
                }
              }
              return Column(children: rows);
            },
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Reusable Interactive Hover Surface
// ─────────────────────────────────────────────────────────────────────────────

class _HoverSurface extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final Color accentColor;
  final Color? backgroundColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  const _HoverSurface({
    required this.child,
    required this.onTap,
    required this.accentColor,
    this.backgroundColor,
    this.borderRadius = 18,
    this.padding = const EdgeInsets.all(16),
  });

  @override
  State<_HoverSurface> createState() => _HoverSurfaceState();
}

class _HoverSurfaceState extends State<_HoverSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final bg = widget.backgroundColor ?? context.surface;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: Border.all(
            color: _hovered
                ? widget.accentColor.withValues(alpha: 0.45)
                : context.border,
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: _hovered
                  ? widget.accentColor.withValues(alpha: isDark ? 0.14 : 0.08)
                  : Colors.black.withValues(alpha: isDark ? 0.16 : 0.025),
              blurRadius: _hovered ? 18 : 12,
              offset: Offset(0, _hovered ? 5 : 3),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(widget.borderRadius),
            child: Padding(
              padding: widget.padding,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Executive KPI Metric Card
// ─────────────────────────────────────────────────────────────────────────────

class _KpiMetricCard extends StatelessWidget {
  final String label;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;
  final bool isLoading;
  final bool compact;
  final VoidCallback onTap;

  const _KpiMetricCard({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.isLoading,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _HoverSurface(
      accentColor: color,
      borderRadius: 18,
      padding: EdgeInsets.all(compact ? 14 : 18),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(compact ? 8 : 9),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: color, size: compact ? 17 : 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 11.5 : 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textSecondary,
                  ),
                ),
              ),
              Icon(
                Iconsax.arrow_right_3,
                size: 13,
                color: context.textSecondary.withValues(alpha: 0.6),
              ),
            ],
          ),
          SizedBox(height: compact ? 12 : 14),
          if (isLoading)
            Container(
              height: 22,
              width: 84,
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(6),
              ),
            )
          else
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 18 : 22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: context.textPrimary,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            isLoading ? 'Loading...' : subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 10.5 : 11.5,
              fontWeight: FontWeight.w500,
              color: context.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Monthly Attendance Strip Cell
// ─────────────────────────────────────────────────────────────────────────────

class _SummaryStatCell extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;

  const _SummaryStatCell({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: color, size: 16),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: context.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: context.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Quick Workspace Shortcut Model & Tile
// ─────────────────────────────────────────────────────────────────────────────

class _WorkspaceShortcut {
  final String label;
  final String hint;
  final IconData icon;
  final Color color;
  final String route;

  const _WorkspaceShortcut({
    required this.label,
    required this.hint,
    required this.icon,
    required this.color,
    required this.route,
  });
}

class _WorkspaceTile extends StatelessWidget {
  final _WorkspaceShortcut item;
  final VoidCallback onTap;

  const _WorkspaceTile({
    required this.item,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _HoverSurface(
      accentColor: item.color,
      backgroundColor: context.card,
      borderRadius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: item.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(item.icon, color: item.color, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  item.hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: context.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
