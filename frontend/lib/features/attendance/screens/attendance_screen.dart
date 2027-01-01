import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:dio/dio.dart';
import 'package:iconsax/iconsax.dart';
import 'package:universal_html/html.dart' as html;
import 'dart:async';
import 'dart:convert';
import '../../../core/theme/app_theme.dart';
import '../../../core/services/api_service.dart';
import '../../../core/constants/app_constants.dart';
import '../../auth/providers/auth_provider.dart';
import 'package:nepali_utils/nepali_utils.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/providers/date_provider.dart';
import '../../../core/providers/settings_provider.dart';
import 'employee_attendance_logs_screen.dart';
import '../widgets/live_attendance_timer.dart';
import '../widgets/attendance_analytics_chart.dart';
import '../../../shared/widgets/responsive_grid_list.dart';
import '../../../shared/widgets/nepali_date_picker.dart';

// ─── Date helper ─────────────────────────────────────────────────────────────
String _formatDate(String? raw, {String? fallback}) {
  NepaliDateTime? parseDate(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      if (s.contains('T')) return DateTime.parse(s).toNepaliDateTime();
      return NepaliDateTime.parse(s);
    } catch (_) {
      try {
        return DateTime.parse(s).toNepaliDateTime();
      } catch (_) {
        return null;
      }
    }
  }

  final dt = parseDate(raw);
  if (dt == null) return fallback ?? 'Unknown date';
  return NepaliDateFormat('dd MMMM yyyy').format(dt);
}

String _formatRemoteDate(String? isoString) {
  if (isoString == null) return 'N/A';
  try {
    final dt = DateTime.parse(isoString);
    return '${dt.day}/${dt.month}/${dt.year} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  } catch (_) {
    return isoString;
  }
}

class AttendanceScreen extends ConsumerStatefulWidget {
  const AttendanceScreen({super.key});

  @override
  ConsumerState<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends ConsumerState<AttendanceScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  bool _isCheckedIn = false;
  bool _hasCheckedOutToday = false;
  bool _isLoading = false;
  bool _downloadingReport = false;
  String? _checkInTime;
  int _completedSecondsToday = 0;
  int _elapsedSecondsToday = 0;
  DateTime _statusFetchedAt = DateTime.now();
  DateTime _historyFetchedAt = DateTime.now();
  String? _lastAction;
  Map<String, dynamic>? _stats;
  List _dailyHistory = [];
  List _employees = [];
  bool _employeesLoading = false;
  String _employeeSearch = '';
  late TabController _adminTabs;

  // Remote work permission state
  bool? _hasRemotePermission;
  String _remoteStatus = 'inactive'; // 'active' | 'scheduled' | 'expired' | 'inactive'
  double? _myRemoteLat;
  double? _myRemoteLng;
  String? _remoteFromDate;
  String? _remoteToDate;
  bool _hasPendingRemoteRequest = false;
  double? _pendingRemoteLat;
  double? _pendingRemoteLng;
  String? _pendingRemoteFromDate;
  String? _pendingRemoteToDate;
  List _remoteEmployees = [];
  List _pendingRemoteRequests = [];
  bool _remoteLoading = false;

  // Attendance correction requests
  List _myCorrectionRequests = [];
  List _pendingCorrectionRequests = [];
  String _adminCorrectionStatus = 'pending';
  List _adminCorrectionRequests = [];
  bool _correctionLoading = false;

  // Overtime approval requests
  List _myOvertimeRequests = [];
  List _pendingOvertimeRequests = [];
  String _adminOvertimeStatus = 'pending';
  List _adminOvertimeRequests = [];
  bool _overtimeLoading = false;

  // Late arrival requests
  List _myLateArrivalRequests = [];
  List _pendingLateArrivalRequests = [];
  String _adminLateArrivalStatus = 'pending';
  List _adminLateArrivalRequests = [];
  bool _lateArrivalLoading = false;

  // Schedule, Check-Out Mode & Overtime state (today status)
  String _checkoutMode = 'auto'; // 'manual' | 'auto'
  bool _enforceCheckInWindow = false;
  String? _shiftCheckInTime;
  String? _shiftCheckOutTime;
  String? _firstCheckInTime;
  bool _overtimeEnabled = true;
  String _overtimePolicyMode = 'strict_checkin_and_shift';
  int _overtimeCheckInGraceMinutes = 10;
  int _overtimeGraceMinutes = 10;
  bool _deductBreaksFromOvertime = false;
  bool _requireOvertimeApproval = true;
  int _eligibleOvertimeMinutesToday = 0;
  bool _isWithinCheckInWindow = true;
  String? _checkInWindowMessage;
  bool _isAutoCheckedOutToday = false;
  int _overtimeMinutesToday = 0;
  String _overtimeLabelToday = '';

  // Independent Break & Work Activity state
  Map<String, dynamic>? _activeActivity;
  int _todayBreakMinutes = 0;
  int _todayWorkActivityMinutes = 0;
  int _maxDailyBreakMinutes = 60;
  bool _isHighBreakToday = false;
  List _todayActivities = [];
  String _selectedActivityCategory = 'lunch';
  final _activityNoteCtrl = TextEditingController();
  bool _activityActionLoading = false;

  // Admin live presence & break status keyed by employee_id
  Map<int, Map<String, dynamic>> _adminTodayPresence = {};

  // Geofence & Governance Settings state
  final _officeLatCtrl = TextEditingController();
  final _officeLngCtrl = TextEditingController();
  final _officeRadiusCtrl = TextEditingController(text: '100');
  final _maxFreeCorrectionsCtrl = TextEditingController(text: '2');
  final _correctionPenaltyCtrl = TextEditingController(text: '0.5');
  final _overtimeCheckInGraceCtrl = TextEditingController(text: '10');
  final _overtimeGraceCtrl = TextEditingController(text: '10');
  final _maxDailyBreakCtrl = TextEditingController(text: '60');
  bool _enableInOffice = true;
  bool _enableRemote = true;
  bool _enableDailyPerformance = true;
  bool _countRejectedCorrections = false;
  String _settingsCheckoutMode = 'auto';
  bool _settingsEnforceCheckInWindow = false;
  bool _settingsOvertimeEnabled = true;
  String _settingsOvertimePolicyMode = 'strict_checkin_and_shift';
  bool _settingsDeductBreaksFromOvertime = false;
  bool _settingsRequireOvertimeApproval = true;
  TimeOfDay? _settingsCheckInTime = const TimeOfDay(hour: 9, minute: 30);
  TimeOfDay? _settingsCheckOutTime = const TimeOfDay(hour: 17, minute: 0);
  bool _geofenceLoading = false;
  bool _geofenceSaving = false;
  bool _detectingOfficeLocation = false;

  int _selectedAdminTab = 0;
  Timer? _autoCheckInTimer;
  Completer<void>? _autoPromptCompleter;
  bool _autoCancelled = false;
  bool _autoInFlight = false;
  bool _hasPromptedAutoCheckIn = true;
  bool _hasPromptedAutoCheckOut = true;
  String _lastAutoPromptDay = '';

  String _todayKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month}-${now.day}';
  }

  void _cancelPendingAutoTimer({bool clearBanner = true}) {
    _autoCancelled = true;
    _autoCheckInTimer?.cancel();
    _autoCheckInTimer = null;
    if (clearBanner && mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }
    if (_autoPromptCompleter != null && !_autoPromptCompleter!.isCompleted) {
      _autoPromptCompleter!.complete();
    }
    _autoPromptCompleter = null;
  }

  @override
  void initState() {
    super.initState();
    _adminTabs = TabController(length: 6, vsync: this);
    _adminTabs.addListener(() {
      if (_adminTabs.indexIsChanging || _adminTabs.index != _selectedAdminTab) {
        if (mounted) {
          setState(() => _selectedAdminTab = _adminTabs.index);
          if (_adminTabs.index == 3) {
            _loadOvertimeRequests();
          } else if (_adminTabs.index == 4) {
            _loadLateArrivalRequests();
          } else if (_adminTabs.index == 5) {
            _loadGeofenceSettings();
          }
        }
      }
    });
    WidgetsBinding.instance.addObserver(this);
    _loadAll().then((_) {
      _lastAutoPromptDay = _todayKey();
      _hasPromptedAutoCheckIn = false;
      _hasPromptedAutoCheckOut = false;
      _attemptAutoAttendance();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoCancelled = true;
    _autoCheckInTimer?.cancel();
    if (_autoPromptCompleter != null && !_autoPromptCompleter!.isCompleted) {
      _autoPromptCompleter!.complete();
    }
    _adminTabs.dispose();
    _officeLatCtrl.dispose();
    _officeLngCtrl.dispose();
    _officeRadiusCtrl.dispose();
    _maxFreeCorrectionsCtrl.dispose();
    _correctionPenaltyCtrl.dispose();
    _overtimeCheckInGraceCtrl.dispose();
    _overtimeGraceCtrl.dispose();
    _maxDailyBreakCtrl.dispose();
    _activityNoteCtrl.dispose();
    super.dispose();
  }

  TimeOfDay? _parseTimeOfDay(String? raw) {
    if (raw == null || raw.trim().isEmpty || raw == 'null') return null;
    final parts = raw.trim().split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return TimeOfDay(hour: h, minute: m);
  }

  String? _formatTimeForApi(TimeOfDay? t) {
    if (t == null) return null;
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';
  }

  String _formatTime12h(String? raw) {
    final t = _parseTimeOfDay(raw);
    if (t == null) return '--:--';
    final period = t.hour >= 12 ? 'PM' : 'AM';
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${h12.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} $period';
  }

  String _formatTimeOfDay12h(TimeOfDay? t) {
    if (t == null) return 'Not set';
    final period = t.hour >= 12 ? 'PM' : 'AM';
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${h12.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} $period';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final isAdmin = ref.read(currentUserProvider)?.canManage ?? false;
      if (!isAdmin) {
        Future.wait([
          _loadTodayStatus(),
          _loadDailyHistory(),
          _loadMyRemoteStatus(),
        ]).then((_) {
          _attemptAutoAttendance();
        });
      }
    }
  }

  bool _isNowInsideConfiguredShift() {
    if (_enforceCheckInWindow && !_isWithinCheckInWindow) return false;
    final start = _parseTimeOfDay(_shiftCheckInTime);
    final end = _parseTimeOfDay(_shiftCheckOutTime);
    if (start == null || end == null) return false;
    final now = DateTime.now();
    final nowMins = now.hour * 60 + now.minute;
    // Allow Auto Check-In up to 5 minutes early (e.g. 09:25 AM for a 09:30 AM shift)
    final startMins = ((start.hour * 60 + start.minute) - 5).clamp(0, 1439);
    final endMins = end.hour * 60 + end.minute;
    return nowMins >= startMins && nowMins <= endMins;
  }

  bool _isNowAtOrAfterShiftEnd() {
    final end = _parseTimeOfDay(_shiftCheckOutTime);
    if (end == null) return false;
    final now = DateTime.now();
    final nowMins = now.hour * 60 + now.minute;
    final endMins = end.hour * 60 + end.minute;
    return nowMins >= endMins;
  }

  Future<void> _attemptAutoAttendance() async {
    final dayKey = _todayKey();
    if (_lastAutoPromptDay != dayKey) {
      _lastAutoPromptDay = dayKey;
      _hasPromptedAutoCheckIn = false;
      _hasPromptedAutoCheckOut = false;
    }
    if (!_isCheckedIn && !_hasCheckedOutToday) {
      await _attemptAutoCheckIn();
    } else if (_isCheckedIn && _isNowAtOrAfterShiftEnd()) {
      await _attemptAutoCheckOut();
    }
  }

  bool _isPositionWithinAllowedGeofence(Position pos) {
    final settings = ref.read(orgSettingsProvider);
    if (settings.enableInOfficeAttendance &&
        settings.officeLatitude != null &&
        settings.officeLongitude != null) {
      final officeDist = Geolocator.distanceBetween(
        pos.latitude,
        pos.longitude,
        settings.officeLatitude!,
        settings.officeLongitude!,
      );
      if (officeDist <= settings.allowedAttendanceRadius) {
        return true;
      }
    }
    if (settings.enableRemoteAttendance &&
        _remoteStatus == 'active' &&
        _myRemoteLat != null &&
        _myRemoteLng != null) {
      final remoteDist = Geolocator.distanceBetween(
        pos.latitude,
        pos.longitude,
        _myRemoteLat!,
        _myRemoteLng!,
      );
      if (remoteDist <= 50.0) {
        return true;
      }
    }
    return false;
  }

  Future<void> _attemptAutoCheckIn() async {
    if (!mounted || _autoInFlight || _isLoading || _hasPromptedAutoCheckIn) {
      return;
    }
    final isAdmin = ref.read(currentUserProvider)?.canManage ?? false;
    if (isAdmin) return;
    if (_checkoutMode != 'auto') return;
    if (_isCheckedIn || _hasCheckedOutToday) return;
    if (!_isNowInsideConfiguredShift()) return;

    _autoInFlight = true;
    try {
      // Refresh org settings so office coordinates/radius are available for pre-check
      await ref.read(orgSettingsProvider.notifier).loadSettings();
      if (!mounted) return;

      Position pos;
      try {
        pos = await _getLocation();
      } catch (_) {
        return; // Location unavailable/denied — stay silent, user can tap manual Clock In
      }
      if (!mounted) return;
      if (!_isPositionWithinAllowedGeofence(pos)) {
        return; // Outside office & active WFH geofence — do not show countdown
      }

      _hasPromptedAutoCheckIn = true;
      _cancelPendingAutoTimer();
      _autoCancelled = false;
      final completer = Completer<void>();
      _autoPromptCompleter = completer;

      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('📍 Auto Mode: Checking you in within geofence…'),
        duration: const Duration(seconds: 5),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'CANCEL',
          onPressed: _cancelPendingAutoTimer,
        ),
      ));

      _autoCheckInTimer = Timer(const Duration(seconds: 5), () async {
        if (!_autoCancelled &&
            !_isLoading &&
            mounted &&
            !_isCheckedIn &&
            !_hasCheckedOutToday) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          await _performAutoCheckIn(pos);
        }
        if (!completer.isCompleted) completer.complete();
        if (identical(_autoPromptCompleter, completer)) {
          _autoPromptCompleter = null;
        }
      });

      await completer.future;
    } finally {
      _autoInFlight = false;
    }
  }

  Future<void> _performAutoCheckIn(Position pos) async {
    if (_isLoading || _isCheckedIn || _hasCheckedOutToday || !mounted) return;
    setState(() => _isLoading = true);
    try {
      final res = await ApiService().post(AppConstants.checkIn, data: {
        'latitude': pos.latitude.toString(),
        'longitude': pos.longitude.toString(),
      });
      if (!mounted) return;
      setState(() {
        _isCheckedIn = true;
        _checkInTime = res.data['check_in_time']?.toString();
        _elapsedSecondsToday = _completedSecondsToday;
        _statusFetchedAt = DateTime.now();
        _lastAction = 'Auto checked in at $_checkInTime';
      });
      _showSnack('Auto checked-in — welcome!', AppColors.success);
      await _loadTodayStatus();
      await _loadStats();
      await _loadDailyHistory();
    } catch (e) {
      if (!mounted) return;
      final msg = ApiService.getErrorMessage(e);
      if (!msg.toLowerCase().contains('radius')) {
        _showSnack('Auto check-in skipped: $msg', AppColors.warning);
      }
      await _loadTodayStatus();
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _attemptAutoCheckOut() async {
    if (!mounted || _autoInFlight || _isLoading || _hasPromptedAutoCheckOut) {
      return;
    }
    final isAdmin = ref.read(currentUserProvider)?.canManage ?? false;
    if (isAdmin) return;
    if (_checkoutMode != 'auto') return;
    if (!_isCheckedIn) return;
    if (!_isNowAtOrAfterShiftEnd()) return;

    _autoInFlight = true;
    try {
      await ref.read(orgSettingsProvider.notifier).loadSettings();
      if (!mounted) return;

      Position pos;
      try {
        pos = await _getLocation();
      } catch (_) {
        return; // Location unavailable/denied — stay silent, user can tap manual Clock Out
      }
      if (!mounted) return;
      if (!_isPositionWithinAllowedGeofence(pos)) {
        return; // Outside office & active WFH geofence — do not auto check out
      }

      _hasPromptedAutoCheckOut = true;
      _cancelPendingAutoTimer();
      _autoCancelled = false;
      final completer = Completer<void>();
      _autoPromptCompleter = completer;

      final end = _parseTimeOfDay(_shiftCheckOutTime);
      int previewOt = 0;
      if (_overtimeEnabled && !_requireOvertimeApproval && end != null) {
        final now = DateTime.now();
        final nowMins = now.hour * 60 + now.minute;
        final endMins = end.hour * 60 + end.minute;
        final afterEnd = nowMins - endMins;
        if (afterEnd > _overtimeGraceMinutes) {
          final breakDeduct =
              _deductBreaksFromOvertime ? _todayBreakMinutes : 0;
          if (_overtimePolicyMode == 'after_checkout_only') {
            final adj = afterEnd - breakDeduct;
            if (adj > _overtimeGraceMinutes) {
              previewOt = adj;
            }
          } else {
            final start = _parseTimeOfDay(_shiftCheckInTime);
            final firstCi = _parseTimeOfDay(_firstCheckInTime ?? _checkInTime);
            if (start != null && firstCi != null) {
              final startMins = start.hour * 60 + start.minute;
              final firstCiMins = firstCi.hour * 60 + firstCi.minute;
              final shiftDur = endMins - startMins;
              final lateness = firstCiMins - startMins;
              final extraSecs =
                  DateTime.now().difference(_statusFetchedAt).inSeconds;
              final workedMins =
                  ((_elapsedSecondsToday + extraSecs) / 60).floor() -
                      breakDeduct;
              final netOverShift = workedMins - shiftDur;
              final eligible =
                  netOverShift < afterEnd ? netOverShift : afterEnd;
              if (_overtimePolicyMode == 'strict_checkin_and_shift') {
                if (lateness <= _overtimeCheckInGraceMinutes &&
                    eligible > _overtimeGraceMinutes) {
                  previewOt = eligible;
                }
              } else {
                if (eligible > _overtimeGraceMinutes) {
                  previewOt = eligible;
                }
              }
            } else {
              previewOt = _overtimeMinutesToday;
            }
          }
        }
      }
      if (_overtimeEnabled && _requireOvertimeApproval && _overtimeMinutesToday > 0) {
        previewOt = _overtimeMinutesToday;
      }
      final toastText = previewOt > 0
          ? 'Auto Mode: Checking you out (+${previewOt}m Overtime)…'
          : 'Auto Mode: Shift ended — checking you out within geofence…';

      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(toastText),
        duration: const Duration(seconds: 5),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'CANCEL',
          onPressed: _cancelPendingAutoTimer,
        ),
      ));

      _autoCheckInTimer = Timer(const Duration(seconds: 5), () async {
        if (!_autoCancelled && !_isLoading && mounted && _isCheckedIn) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          await _performAutoCheckOut(pos);
        }
        if (!completer.isCompleted) completer.complete();
        if (identical(_autoPromptCompleter, completer)) {
          _autoPromptCompleter = null;
        }
      });

      await completer.future;
    } finally {
      _autoInFlight = false;
    }
  }

  void _showCheckOutResultSnack({
    required bool isAuto,
    required int otMins,
    required String otLabel,
    required int eligibleOtMins,
    required bool canRequestOt,
  }) {
    if (!mounted) return;
    if (otMins > 0) {
      final label = otLabel.isNotEmpty ? otLabel : '+${otMins}m OT';
      _showSnack(
        isAuto
            ? 'Auto checked out! Overtime recorded ($label)'
            : 'Checked out successfully! Overtime recorded ($label)',
        isAuto ? AppColors.success : const Color(0xFFD97706),
      );
      return;
    }
    if (canRequestOt && eligibleOtMins > 0) {
      setState(() => _eligibleOvertimeMinutesToday = eligibleOtMins);
      final dur = _formatDurationMins(eligibleOtMins);
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${isAuto ? 'Auto checked out' : 'Checked out'}! $dur extra time detected — tap REQUEST OT for admin approval.',
          ),
          backgroundColor: const Color(0xFFD97706),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 10),
          action: SnackBarAction(
            label: 'REQUEST OT',
            textColor: Colors.white,
            onPressed: () {
              if (mounted) _showOvertimeRequestSheet();
            },
          ),
        ),
      );
      return;
    }
    _showSnack(
      isAuto
          ? 'Auto checked out — see you tomorrow!'
          : 'Checked out successfully!',
      AppColors.success,
    );
  }

  Future<void> _performAutoCheckOut(Position pos) async {
    if (_isLoading || !_isCheckedIn || !mounted) return;
    setState(() => _isLoading = true);
    try {
      final res = await ApiService().post(AppConstants.checkOut, data: {
        'latitude': pos.latitude.toString(),
        'longitude': pos.longitude.toString(),
        'is_auto': true,
      });
      if (!mounted) return;
      final otMins = ((res.data['overtime_minutes'] ?? 0) as num).toInt();
      final otLabel = (res.data['overtime_label'] ?? '').toString();
      final eligibleOtMins =
          ((res.data['eligible_overtime_minutes'] ?? 0) as num).toInt();
      final canRequestOt = res.data['can_request_overtime'] == true;
      final outTime = res.data['check_out_time']?.toString().split('.').first;
      setState(() {
        _isCheckedIn = false;
        _hasCheckedOutToday = true;
        _isAutoCheckedOutToday = res.data['is_auto_checked_out'] == true;
        _overtimeMinutesToday = otMins;
        _overtimeLabelToday = otLabel;
        if (eligibleOtMins > 0) {
          _eligibleOvertimeMinutesToday = eligibleOtMins;
        }
        _lastAction = 'Auto checked out at ${outTime ?? '--:--'}';
      });
      _showCheckOutResultSnack(
        isAuto: true,
        otMins: otMins,
        otLabel: otLabel,
        eligibleOtMins: eligibleOtMins,
        canRequestOt: canRequestOt,
      );
      await _loadTodayStatus();
      await _loadStats();
      await _loadDailyHistory();
    } catch (e) {
      if (!mounted) return;
      final msg = ApiService.getErrorMessage(e);
      if (!msg.toLowerCase().contains('radius')) {
        _showSnack('Auto check-out skipped: $msg', AppColors.warning);
      }
      await _loadTodayStatus();
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadAll() async {
    setState(() => _isLoading = true);
    final isAdmin = ref.read(currentUserProvider)?.canManage ?? false;
    if (!isAdmin) {
      await Future.wait([
        _loadTodayStatus(),
        _loadStats(),
        _loadDailyHistory(),
        _loadMyRemoteStatus(),
        _loadMyCorrectionRequests(),
        _loadMyOvertimeRequests(),
        _loadMyLateArrivalRequests(),
      ]);
    } else {
      await Future.wait([
        _loadEmployees(),
        _loadRemoteList(),
        _loadPendingCorrections(),
        _loadOvertimeRequests(),
        _loadLateArrivalRequests(),
        _loadGeofenceSettings(),
      ]);
    }
    if (mounted) setState(() => _isLoading = false);
  }

  Future<void> _loadTodayStatus() async {
    try {
      final res = await ApiService()
          .get('${AppConstants.attendanceBase}/today-status/');
      if (mounted) {
        final d = res.data;
        setState(() {
          _isCheckedIn = d['is_checked_in'] == true;
          _checkInTime = d['check_in_time']?.toString();
          _firstCheckInTime = d['first_check_in_time']?.toString();
          _hasCheckedOutToday = d['has_checked_out_today'] == true;
          _completedSecondsToday =
              ((d['completed_seconds_today'] ?? 0) as num).toInt();
          _elapsedSecondsToday =
              ((d['elapsed_seconds_today'] ?? _completedSecondsToday) as num)
                  .toInt();
          _checkoutMode = (d['checkout_mode'] ?? 'manual').toString();
          _enforceCheckInWindow = d['enforce_check_in_window'] == true;
          _shiftCheckInTime = d['check_in_time_window']?.toString();
          _shiftCheckOutTime = d['check_out_time_window']?.toString();
          _overtimeEnabled = d['overtime_enabled'] ?? true;
          _overtimePolicyMode =
              (d['overtime_policy_mode'] ?? 'strict_checkin_and_shift')
                  .toString();
          _overtimeCheckInGraceMinutes =
              ((d['overtime_checkin_grace_minutes'] ?? 10) as num).toInt();
          _overtimeGraceMinutes =
              ((d['overtime_grace_minutes'] ?? 10) as num).toInt();
          _deductBreaksFromOvertime =
              d['deduct_breaks_from_overtime'] == true;
          _requireOvertimeApproval = d['require_overtime_approval'] ?? true;
          _eligibleOvertimeMinutesToday =
              ((d['eligible_overtime_minutes_today'] ?? 0) as num).toInt();
          _isWithinCheckInWindow = d['is_within_check_in_window'] != false;
          _checkInWindowMessage = d['check_in_window_message']?.toString();
          _isAutoCheckedOutToday = d['is_auto_checked_out_today'] == true;
          _overtimeMinutesToday =
              ((d['overtime_minutes_today'] ?? 0) as num).toInt();
          _overtimeLabelToday = (d['overtime_label_today'] ?? '').toString();
          _activeActivity = d['active_activity'] is Map
              ? Map<String, dynamic>.from(d['active_activity'] as Map)
              : null;
          _todayBreakMinutes =
              ((d['today_break_minutes'] ?? 0) as num).toInt();
          _todayWorkActivityMinutes =
              ((d['today_work_activity_minutes'] ?? 0) as num).toInt();
          _maxDailyBreakMinutes =
              ((d['max_daily_break_minutes'] ?? 60) as num).toInt();
          _isHighBreakToday = d['is_high_break_today'] == true;
          _todayActivities = d['today_activities'] is List
              ? List.from(d['today_activities'] as List)
              : [];
          _statusFetchedAt = DateTime.now();
        });
      }
    } catch (_) {}
  }

  Future<void> _startWorkActivity() async {
    if (_activityActionLoading) return;
    final note = _activityNoteCtrl.text.trim();
    if (_selectedActivityCategory == 'other' && note.isEmpty) {
      _showSnack('⚠️ Please enter a brief reason when selecting Other.',
          AppColors.warning);
      return;
    }
    setState(() => _activityActionLoading = true);
    try {
      final res = await ApiService().post(
        '${AppConstants.attendanceBase}/activities/start/',
        data: {
          'category': _selectedActivityCategory,
          'note': note,
        },
      );
      if (!mounted) return;
      _activityNoteCtrl.clear();
      final d = res.data;
      final act = d['activity'] is Map
          ? Map<String, dynamic>.from(d['activity'] as Map)
          : null;
      setState(() {
        _activeActivity = act;
        _todayBreakMinutes =
            ((d['today_break_minutes'] ?? _todayBreakMinutes) as num).toInt();
        _todayWorkActivityMinutes = ((d['today_work_activity_minutes'] ??
                _todayWorkActivityMinutes) as num)
            .toInt();
        _isHighBreakToday = d['is_high_break_today'] == true;
        if (d['today_activities'] is List) {
          _todayActivities = List.from(d['today_activities'] as List);
        }
        _statusFetchedAt = DateTime.now();
      });
      final label = act?['category_label']?.toString() ?? 'Activity';
      _showSnack('⏱️ Started $label', AppColors.primary);
      await _loadDailyHistory();
    } catch (e) {
      if (mounted) {
        _showSnack('⚠️ ${ApiService.getErrorMessage(e)}', AppColors.warning);
      }
    } finally {
      if (mounted) setState(() => _activityActionLoading = false);
    }
  }

  Future<void> _endWorkActivity() async {
    if (_activityActionLoading) return;
    setState(() => _activityActionLoading = true);
    try {
      final res = await ApiService().post(
        '${AppConstants.attendanceBase}/activities/end/',
      );
      if (!mounted) return;
      final d = res.data;
      final closed = d['activity'] is Map ? d['activity'] as Map : null;
      final label = closed?['category_label']?.toString() ?? 'Activity';
      final mins = ((closed?['duration_minutes'] ?? 0) as num).toInt();
      setState(() {
        _activeActivity = null;
        _todayBreakMinutes =
            ((d['today_break_minutes'] ?? _todayBreakMinutes) as num).toInt();
        _todayWorkActivityMinutes = ((d['today_work_activity_minutes'] ??
                _todayWorkActivityMinutes) as num)
            .toInt();
        _isHighBreakToday = d['is_high_break_today'] == true;
        if (d['today_activities'] is List) {
          _todayActivities = List.from(d['today_activities'] as List);
        }
        _statusFetchedAt = DateTime.now();
      });
      _showSnack('Ended $label (${mins}m logged)', AppColors.success);
      await _loadDailyHistory();
    } catch (e) {
      if (mounted) {
        _showSnack('⚠️ ${ApiService.getErrorMessage(e)}', AppColors.warning);
      }
    } finally {
      if (mounted) setState(() => _activityActionLoading = false);
    }
  }

  String _formatDurationMins(int mins) {
    if (mins <= 0) return '0m';
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  Future<void> _downloadMyMonthlyAttendance() async {
    if (_downloadingReport) return;
    final user = ref.read(currentUserProvider);
    if (user?.employeeId == null) {
      _showSnack('No employee profile linked to this account.', AppColors.error);
      return;
    }

    final selectedPeriod = ref.read(nepaliDateProvider);
    final year = selectedPeriod.year;
    final month = selectedPeriod.month ?? NepaliDateTime.now().month;
    final monthStr = month.toString().padLeft(2, '0');
    final filename = 'my_attendance_${year}_$monthStr.csv';

    setState(() => _downloadingReport = true);
    try {
      if (kIsWeb) {
        final res = await ApiService().get(
          '${AppConstants.attendanceBase}/my-monthly-report/',
          queryParams: {'year': year, 'month': month},
        );
        final csvData = res.data.toString();
        final bytes = utf8.encode(csvData);
        final blob = html.Blob([bytes], 'text/csv;charset=utf-8');
        final urlObj = html.Url.createObjectUrlFromBlob(blob);
        html.AnchorElement(href: urlObj)
          ..setAttribute('download', filename)
          ..click();
        html.Url.revokeObjectUrl(urlObj);
        if (mounted) {
          _showSnack('Downloaded $filename', AppColors.success);
        }
      } else {
        final token = await ApiService().getAccessToken();
        if (token == null || token.isEmpty) {
          _showSnack('Please sign in again to download.', AppColors.error);
          return;
        }
        final uri = Uri.parse(
          '${AppConstants.baseUrl}${AppConstants.attendanceBase}/my-monthly-report/?year=$year&month=$month&token=$token',
        );
        final launched =
            await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (mounted) {
          _showSnack(
            launched
                ? 'Downloading attendance report ($year-$monthStr)...'
                : 'Unable to open browser to download report.',
            launched ? AppColors.success : AppColors.error,
          );
        }
      }
    } catch (e) {
      if (mounted) {
        _showSnack(ApiService.getErrorMessage(e), AppColors.error);
      }
    } finally {
      if (mounted) setState(() => _downloadingReport = false);
    }
  }

  Future<void> _loadStats() async {
    try {
      final user = ref.read(currentUserProvider);
      if (user?.employeeId == null) return;
      final res = await ApiService().get(
        '${AppConstants.attendanceBase}/total-working-hour/${user!.employeeId}/',
      );
      if (mounted) setState(() => _stats = res.data);
    } catch (_) {}
  }

  Future<void> _loadDailyHistory() async {
    try {
      final user = ref.read(currentUserProvider);
      if (user?.employeeId == null) return;
      final res = await ApiService().get(
        '${AppConstants.attendanceBase}/list/',
        queryParams: {'employee': user!.employeeId},
      );
      if (!mounted) return;
      final all =
          res.data is List ? res.data as List : (res.data['results'] ?? []);
      final myLogs =
          all.where((a) => a['employee_id'] == user.employeeId).toList();
      setState(() {
        _dailyHistory = myLogs;
        _historyFetchedAt = DateTime.now();
      });
    } catch (_) {}
  }

  Future<void> _loadEmployees() async {
    setState(() => _employeesLoading = true);
    try {
      final results = await Future.wait([
        ApiService().get('${AppConstants.organizationBase}/employees/'),
        ApiService()
            .get('${AppConstants.attendanceBase}/today-attendance-status/')
            .catchError((_) => Response(
                  requestOptions: RequestOptions(path: ''),
                  data: const [],
                )),
      ]);
      if (mounted) {
        final empRes = results[0];
        final presRes = results[1];
        final presMap = <int, Map<String, dynamic>>{};
        if (presRes.data is List) {
          for (final item in (presRes.data as List)) {
            if (item is Map && item['employee_id'] != null) {
              final id = (item['employee_id'] as num).toInt();
              presMap[id] = Map<String, dynamic>.from(item);
            }
          }
        }
        setState(() {
          _employees = empRes.data is List
              ? empRes.data
              : (empRes.data['results'] ?? []);
          _adminTodayPresence = presMap;
          _employeesLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _employeesLoading = false);
    }
  }

  Future<void> _loadMyRemoteStatus() async {
    try {
      final res = await ApiService()
          .get('${AppConstants.attendanceBase}/remote-work-permission/me/');
      if (mounted) {
        final pending = res.data['pending_request'] as Map?;
        setState(() {
          _hasRemotePermission = res.data['has_remote_permission'] == true;
          _remoteStatus = (res.data['remote_status'] ??
                  (_hasRemotePermission == true ? 'active' : 'inactive'))
              .toString();
          _myRemoteLat = (res.data['remote_lat'] as num?)?.toDouble();
          _myRemoteLng = (res.data['remote_lng'] as num?)?.toDouble();
          _remoteFromDate = res.data['from_date']?.toString();
          _remoteToDate = res.data['to_date']?.toString();
          _hasPendingRemoteRequest = res.data['has_pending_request'] == true;
          _pendingRemoteLat = (pending?['latitude'] as num?)?.toDouble();
          _pendingRemoteLng = (pending?['longitude'] as num?)?.toDouble();
          _pendingRemoteFromDate = pending?['from_date']?.toString();
          _pendingRemoteToDate = pending?['to_date']?.toString();
        });
      }
    } catch (_) {}
  }

  Future<void> _loadRemoteList() async {
    setState(() => _remoteLoading = true);
    try {
      final res = await ApiService()
          .get('${AppConstants.attendanceBase}/remote-work-permission/list/');
      final reqRes = await ApiService()
          .get('${AppConstants.attendanceBase}/remote-requests/');
      if (mounted) {
        setState(() {
          _remoteEmployees = res.data is List ? res.data : [];
          _pendingRemoteRequests = reqRes.data is List ? reqRes.data : [];
          _remoteLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _remoteLoading = false);
    }
  }

  String _formatBsRange(String? from, String? to) {
    if (from == null || from.isEmpty) return '';
    final f = _formatDate(from, fallback: from);
    if (to == null || to.isEmpty || to == from) return f;
    final t = _formatDate(to, fallback: to);
    return '$f → $t';
  }

  String _remainingWfhHint(String? toDateStr) {
    if (toDateStr == null || toDateStr.isEmpty) return 'Permanent';
    final endDt = parseNepaliDateString(toDateStr);
    if (endDt == null) return '';
    final now = NepaliDateTime.now();
    final today = NepaliDateTime(now.year, now.month, now.day);
    final diff = endDt.difference(today).inDays;
    if (diff <= 0) return 'Ends today';
    if (diff == 1) return '1 day left';
    return '$diff days left';
  }

  Future<void> _requestRemoteWork(
    String reason, {
    required String fromDate,
    required String toDate,
  }) async {
    try {
      final pos = await _getLocation();
      await ApiService().post(
        '${AppConstants.attendanceBase}/remote-requests/',
        data: {
          'latitude': pos.latitude.toString(),
          'longitude': pos.longitude.toString(),
          'from_date': fromDate,
          'to_date': toDate,
          'reason': reason,
        },
      );
      _showSnack(
          'Remote work request submitted for ${_formatBsRange(fromDate, toDate)}! Awaiting admin approval.',
          AppColors.success);
      await _loadMyRemoteStatus();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _showRemoteWorkRequestDialog() async {
    if (_hasPendingRemoteRequest) {
      _showSnack(
        '⚠️ You already have a pending WFH request (${_formatBsRange(_pendingRemoteFromDate, _pendingRemoteToDate)}). Wait for admin review.',
        AppColors.warning,
      );
      return;
    }

    final today = NepaliDateTime.now();
    final todayDate = NepaliDateTime(today.year, today.month, today.day);
    NepaliDateTime fromDate = todayDate;
    NepaliDateTime toDate = todayDate;
    final reasonCtrl = TextEditingController();
    String? errorMsg;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final daysCount = toDate.difference(fromDate).inDays + 1;
          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text(
              _remoteStatus == 'active' || _remoteStatus == 'scheduled'
                  ? 'Update Remote Work Request'
                  : 'Request Remote Work Approval',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Snapshots your current GPS location (50m radius). Submit from your remote work spot. Permission activates on From Date and auto-revokes after To Date.',
                    style:
                        TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () async {
                            final picked = await showNepaliDatePickerDialog(
                              context: ctx,
                              title: 'WFH From Date (B.S.)',
                              initial: fromDate,
                              minDate: todayDate,
                            );
                            if (picked != null) {
                              setDialogState(() {
                                fromDate = NepaliDateTime(
                                    picked.year, picked.month, picked.day);
                                if (toDate.isBefore(fromDate)) {
                                  toDate = fromDate;
                                }
                                errorMsg = null;
                              });
                            }
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: 'From Date (B.S.) *',
                              prefixIcon:
                                  const Icon(Iconsax.calendar_1, size: 16),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 10),
                            ),
                            child: Text(
                              formatNepaliDate(fromDate),
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () async {
                            final picked = await showNepaliDatePickerDialog(
                              context: ctx,
                              title: 'WFH To Date (B.S.)',
                              initial: toDate.isBefore(fromDate)
                                  ? fromDate
                                  : toDate,
                              minDate: fromDate,
                            );
                            if (picked != null) {
                              setDialogState(() {
                                toDate = NepaliDateTime(
                                    picked.year, picked.month, picked.day);
                                errorMsg = null;
                              });
                            }
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: 'To Date (B.S.) *',
                              prefixIcon:
                                  const Icon(Iconsax.calendar_tick, size: 16),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 10),
                            ),
                            child: Text(
                              formatNepaliDate(toDate),
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Duration: $daysCount day${daysCount == 1 ? '' : 's'} (${_formatBsRange(formatNepaliDate(fromDate), formatNepaliDate(toDate))})',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonCtrl,
                    decoration: const InputDecoration(
                        labelText: 'Reason for remote work *'),
                    maxLines: 3,
                  ),
                  if (errorMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorMsg!,
                      style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.error,
                          fontWeight: FontWeight.w600),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () {
                  if (toDate.isBefore(fromDate)) {
                    setDialogState(() =>
                        errorMsg = 'To Date cannot be earlier than From Date.');
                    return;
                  }
                  if (reasonCtrl.text.trim().isEmpty) {
                    setDialogState(
                        () => errorMsg = 'Please enter a reason for WFH.');
                    return;
                  }
                  Navigator.pop(ctx);
                  _requestRemoteWork(
                    reasonCtrl.text.trim(),
                    fromDate: formatNepaliDate(fromDate),
                    toDate: formatNepaliDate(toDate),
                  );
                },
                child: const Text('Submit'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _actionRemoteRequest(int id, String action) async {
    try {
      await ApiService().post(
        '${AppConstants.attendanceBase}/remote-requests/$id/action/',
        data: {'status': action},
      );
      _showSnack('Request $action successfully!', AppColors.success);
      _loadRemoteList();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _loadMyCorrectionRequests() async {
    try {
      final res = await ApiService()
          .get('${AppConstants.attendanceBase}/correction-requests/');
      if (mounted) {
        setState(() => _myCorrectionRequests =
            res.data is List ? res.data : (res.data['results'] ?? []));
      }
    } catch (_) {}
  }

  Future<void> _loadMyOvertimeRequests() async {
    try {
      final res = await ApiService()
          .get('${AppConstants.attendanceBase}/overtime-requests/');
      if (mounted) {
        setState(() => _myOvertimeRequests =
            res.data is List ? res.data : (res.data['results'] ?? []));
      }
    } catch (_) {}
  }

  Future<void> _loadOvertimeRequests({String? status}) async {
    if (status != null) _adminOvertimeStatus = status;
    setState(() => _overtimeLoading = true);
    try {
      final url = _adminOvertimeStatus == 'all'
          ? '${AppConstants.attendanceBase}/overtime-requests/'
          : '${AppConstants.attendanceBase}/overtime-requests/?status=$_adminOvertimeStatus';
      final res = await ApiService().get(url);

      final pendingRes = await ApiService().get(
          '${AppConstants.attendanceBase}/overtime-requests/?status=pending');
      final pendingList = pendingRes.data is List
          ? pendingRes.data
          : (pendingRes.data['results'] ?? []);

      if (mounted) {
        setState(() {
          _adminOvertimeRequests =
              res.data is List ? res.data : (res.data['results'] ?? []);
          _pendingOvertimeRequests = pendingList;
          _overtimeLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _overtimeLoading = false);
    }
  }

  Future<void> _submitOvertimeRequest({
    required String date,
    required int minutes,
    required String reason,
  }) async {
    try {
      await ApiService().post(
        '${AppConstants.attendanceBase}/overtime-requests/',
        data: {
          'requested_date': date,
          'requested_minutes': minutes,
          'reason': reason,
        },
      );
      _showSnack('Overtime request submitted for admin approval!',
          AppColors.success);
      await _loadMyOvertimeRequests();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _actionOvertimeRequest(
    int id,
    String action,
    int? approvedMinutes,
    String adminNote,
  ) async {
    try {
      await ApiService().patch(
        '${AppConstants.attendanceBase}/overtime-requests/$id/action/',
        data: {
          'status': action,
          if (action == 'approved' && approvedMinutes != null)
            'approved_minutes': approvedMinutes,
          'admin_note': adminNote,
        },
      );
      _showSnack(
        action == 'approved'
            ? 'Overtime request approved!'
            : 'Overtime request rejected.',
        action == 'approved' ? AppColors.success : AppColors.warning,
      );
      await _loadOvertimeRequests();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _showOvertimeRequestSheet() async {
    final nowBs = NepaliDateTime.now();
    final todayBs = NepaliDateTime(nowBs.year, nowBs.month, nowBs.day);
    final minDateAd = DateTime.now().subtract(const Duration(days: 7));
    final minBs = minDateAd.toNepaliDateTime();
    final minDateBs = NepaliDateTime(minBs.year, minBs.month, minBs.day);

    NepaliDateTime selectedDate = todayBs;
    final defaultMins =
        _eligibleOvertimeMinutesToday > 0 ? _eligibleOvertimeMinutesToday : 60;
    final minsCtrl = TextEditingController(text: '$defaultMins');
    final reasonCtrl = TextEditingController();
    String? errorText;
    bool submitting = false;

    String fmtBs(NepaliDateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            backgroundColor: ctx.surface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Iconsax.clock,
                      color: Color(0xFFF59E0B), size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Request Overtime',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: ctx.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Submit for pre-approval (today/upcoming) or claim extra hours worked (up to 7 days back). Overtime displays on logs & reports once approved by Admin.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 14),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final picked = await showNepaliDatePickerDialog(
                          context: ctx,
                          title: 'Overtime Date (B.S.)',
                          initial: selectedDate,
                          minDate: minDateBs,
                        );
                        if (picked != null) {
                          setDialogState(() {
                            selectedDate = NepaliDateTime(
                                picked.year, picked.month, picked.day);
                            errorText = null;
                          });
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Overtime Date (B.S.)',
                          prefixIcon: Icon(Iconsax.calendar, size: 18),
                        ),
                        child: Text(
                          fmtBs(selectedDate),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                            color: ctx.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Quick Duration',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: ctx.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        (30, '30m'),
                        (60, '1h'),
                        (90, '1h 30m'),
                        (120, '2h'),
                      ].map((opt) {
                        final active = minsCtrl.text.trim() == '${opt.$1}';
                        return ChoiceChip(
                          label: Text(opt.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color:
                                    active ? Colors.white : ctx.textPrimary,
                              )),
                          selected: active,
                          selectedColor: const Color(0xFFF59E0B),
                          onSelected: (_) => setDialogState(() {
                            minsCtrl.text = '${opt.$1}';
                            errorText = null;
                          }),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: minsCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setDialogState(() => errorText = null),
                      decoration: InputDecoration(
                        labelText: 'Requested Overtime (Minutes)',
                        hintText: 'e.g. 60',
                        helperText: _eligibleOvertimeMinutesToday > 0 &&
                                fmtBs(selectedDate) == fmtBs(todayBs)
                            ? 'Detected policy-eligible OT today: ${_formatDurationMins(_eligibleOvertimeMinutesToday)}'
                            : 'Enter between 1 and 720 minutes.',
                        prefixIcon: const Icon(Iconsax.timer_1, size: 18),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: reasonCtrl,
                      maxLines: 3,
                      onChanged: (_) => setDialogState(() => errorText = null),
                      decoration: const InputDecoration(
                        labelText: 'Reason for Overtime *',
                        hintText:
                            'e.g. Production deployment, urgent client fix...',
                        prefixIcon: Icon(Iconsax.document_text, size: 18),
                      ),
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        errorText!,
                        style: const TextStyle(
                          color: AppColors.error,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: submitting ? null : () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF59E0B),
                  foregroundColor: Colors.white,
                ),
                onPressed: submitting
                    ? null
                    : () async {
                        final mins = int.tryParse(minsCtrl.text.trim()) ?? 0;
                        final reason = reasonCtrl.text.trim();
                        if (mins < 1 || mins > 720) {
                          setDialogState(() => errorText =
                              'Please enter valid minutes between 1 and 720.');
                          return;
                        }
                        if (reason.isEmpty) {
                          setDialogState(() => errorText =
                              'Please enter a reason for your overtime request.');
                          return;
                        }
                        setDialogState(() => submitting = true);
                        await _submitOvertimeRequest(
                          date: fmtBs(selectedDate),
                          minutes: mins,
                          reason: reason,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                icon: submitting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Iconsax.send_2, size: 16),
                label: Text(submitting ? 'Submitting...' : 'Submit Request'),
              ),
            ],
          );
        },
      ),
    );
    minsCtrl.dispose();
    reasonCtrl.dispose();
  }

  Future<void> _loadMyLateArrivalRequests() async {
    try {
      final res = await ApiService()
          .get('${AppConstants.attendanceBase}/late-arrival-requests/');
      if (mounted) {
        setState(() => _myLateArrivalRequests =
            res.data is List ? res.data : (res.data['results'] ?? []));
      }
    } catch (_) {}
  }

  Future<void> _loadLateArrivalRequests({String? status}) async {
    if (status != null) _adminLateArrivalStatus = status;
    setState(() => _lateArrivalLoading = true);
    try {
      final url = _adminLateArrivalStatus == 'all'
          ? '${AppConstants.attendanceBase}/late-arrival-requests/'
          : '${AppConstants.attendanceBase}/late-arrival-requests/?status=$_adminLateArrivalStatus';
      final res = await ApiService().get(url);

      final pendingRes = await ApiService().get(
          '${AppConstants.attendanceBase}/late-arrival-requests/?status=pending');
      final pendingList = pendingRes.data is List
          ? pendingRes.data
          : (pendingRes.data['results'] ?? []);

      if (mounted) {
        setState(() {
          _adminLateArrivalRequests =
              res.data is List ? res.data : (res.data['results'] ?? []);
          _pendingLateArrivalRequests = pendingList;
          _lateArrivalLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _lateArrivalLoading = false);
    }
  }

  Future<void> _submitLateArrivalRequest({
    required String date,
    required String expectedArrivalTime,
    required String reason,
  }) async {
    try {
      await ApiService().post(
        '${AppConstants.attendanceBase}/late-arrival-requests/',
        data: {
          'requested_date': date,
          'expected_arrival_time': expectedArrivalTime,
          'reason': reason,
        },
      );
      _showSnack('Late arrival request submitted!', AppColors.success);
      await _loadMyLateArrivalRequests();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _actionLateArrivalRequest(
    int id,
    String action,
    String adminNote,
  ) async {
    try {
      await ApiService().patch(
        '${AppConstants.attendanceBase}/late-arrival-requests/$id/action/',
        data: {
          'status': action,
          'admin_note': adminNote,
        },
      );
      _showSnack(
        action == 'approved'
            ? 'Late arrival request approved!'
            : 'Late arrival request rejected.',
        action == 'approved' ? AppColors.success : AppColors.warning,
      );
      await _loadLateArrivalRequests();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _showLateArrivalRequestSheet() async {
    final nowBs = NepaliDateTime.now();
    final todayBs = NepaliDateTime(nowBs.year, nowBs.month, nowBs.day);
    final minDateAd = DateTime.now().subtract(const Duration(days: 3));
    final minBs = minDateAd.toNepaliDateTime();
    final minDateBs = NepaliDateTime(minBs.year, minBs.month, minBs.day);

    NepaliDateTime selectedDate = todayBs;
    TimeOfDay expectedTime = const TimeOfDay(hour: 10, minute: 0);
    final reasonCtrl = TextEditingController();
    String? errorText;
    bool submitting = false;

    String fmtBs(NepaliDateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            backgroundColor: ctx.surface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: const Color(0xFF8B5CF6).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Iconsax.timer_pause,
                      color: Color(0xFF8B5CF6), size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Late Arrival Request',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: ctx.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Notify Admin in advance (today/upcoming) or excuse a recent late arrival (up to 3 days back). Approved late arrivals display on logs/CSV and extend Overtime check-in grace up to your approved arrival time.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 14),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final picked = await showNepaliDatePickerDialog(
                          context: ctx,
                          title: 'Late Arrival Date (B.S.)',
                          initial: selectedDate,
                          minDate: minDateBs,
                        );
                        if (picked != null) {
                          setDialogState(() {
                            selectedDate = NepaliDateTime(
                                picked.year, picked.month, picked.day);
                            errorText = null;
                          });
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Date (B.S.)',
                          prefixIcon: Icon(Iconsax.calendar, size: 18),
                        ),
                        child: Text(
                          fmtBs(selectedDate),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                            color: ctx.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final picked = await showTimePicker(
                          context: ctx,
                          initialTime: expectedTime,
                        );
                        if (picked != null) {
                          setDialogState(() {
                            expectedTime = picked;
                            errorText = null;
                          });
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Expected Arrival Time',
                          prefixIcon: Icon(Iconsax.clock, size: 18),
                        ),
                        child: Text(
                          _formatTimeOfDay12h(expectedTime),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                            color: ctx.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: reasonCtrl,
                      maxLines: 3,
                      onChanged: (_) => setDialogState(() => errorText = null),
                      decoration: const InputDecoration(
                        labelText: 'Reason for Late Arrival *',
                        hintText:
                            'e.g. Morning medical appointment, heavy traffic...',
                        prefixIcon: Icon(Iconsax.document_text, size: 18),
                      ),
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        errorText!,
                        style: const TextStyle(
                          color: AppColors.error,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: submitting ? null : () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF8B5CF6),
                  foregroundColor: Colors.white,
                ),
                onPressed: submitting
                    ? null
                    : () async {
                        final reason = reasonCtrl.text.trim();
                        if (reason.isEmpty) {
                          setDialogState(() => errorText =
                              'Please enter a reason for arriving late.');
                          return;
                        }
                        setDialogState(() => submitting = true);
                        await _submitLateArrivalRequest(
                          date: fmtBs(selectedDate),
                          expectedArrivalTime:
                              _formatTimeForApi(expectedTime) ?? '10:00:00',
                          reason: reason,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                icon: submitting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Iconsax.send_2, size: 16),
                label: Text(submitting ? 'Submitting...' : 'Submit Request'),
              ),
            ],
          );
        },
      ),
    );
    reasonCtrl.dispose();
  }

  Future<void> _loadPendingCorrections({String? status}) async {
    if (status != null) _adminCorrectionStatus = status;
    setState(() => _correctionLoading = true);
    try {
      final url = _adminCorrectionStatus == 'all'
          ? '${AppConstants.attendanceBase}/correction-requests/'
          : '${AppConstants.attendanceBase}/correction-requests/?status=$_adminCorrectionStatus';
      final res = await ApiService().get(url);

      final pendingRes = await ApiService().get(
          '${AppConstants.attendanceBase}/correction-requests/?status=pending');
      final pendingList = pendingRes.data is List
          ? pendingRes.data
          : (pendingRes.data['results'] ?? []);

      if (mounted) {
        setState(() {
          _adminCorrectionRequests =
              res.data is List ? res.data : (res.data['results'] ?? []);
          _pendingCorrectionRequests = pendingList;
          _correctionLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _correctionLoading = false);
    }
  }

  Future<void> _loadGeofenceSettings() async {
    setState(() => _geofenceLoading = true);
    try {
      final res =
          await ApiService().get('${AppConstants.organizationBase}/settings/');
      final d = res.data;
      if (mounted && d != null) {
        setState(() {
          final lat = d['office_latitude'];
          final lng = d['office_longitude'];
          _officeLatCtrl.text =
              (lat != null && lat.toString() != 'null') ? '$lat' : '';
          _officeLngCtrl.text =
              (lng != null && lng.toString() != 'null') ? '$lng' : '';
          _officeRadiusCtrl.text = '${d['allowed_attendance_radius'] ?? 100}';
          _enableInOffice = d['enable_in_office_attendance'] ?? true;
          _enableRemote = d['enable_remote_attendance'] ?? true;
          _enableDailyPerformance = d['enable_daily_performance'] ?? true;
          _maxFreeCorrectionsCtrl.text =
              '${d['max_free_corrections_per_month'] ?? 2}';
          _correctionPenaltyCtrl.text =
              '${d['correction_penalty_points'] ?? 0.5}';
          _countRejectedCorrections =
              d['count_rejected_corrections'] ?? false;
          _settingsCheckoutMode =
              (d['checkout_mode'] ?? 'auto').toString();
          _settingsEnforceCheckInWindow =
              d['enforce_check_in_window'] == true;
          _settingsCheckInTime =
              _parseTimeOfDay(d['check_in_time']?.toString());
          _settingsCheckOutTime =
              _parseTimeOfDay(d['check_out_time']?.toString());
          _settingsOvertimeEnabled = d['overtime_enabled'] ?? true;
          _settingsOvertimePolicyMode =
              (d['overtime_policy_mode'] ?? 'strict_checkin_and_shift')
                  .toString();
          _overtimeCheckInGraceCtrl.text =
              '${d['overtime_checkin_grace_minutes'] ?? 10}';
          _overtimeGraceCtrl.text =
              '${d['overtime_grace_minutes'] ?? 10}';
          _settingsDeductBreaksFromOvertime =
              d['deduct_breaks_from_overtime'] == true;
          _settingsRequireOvertimeApproval =
              d['require_overtime_approval'] ?? true;
          _maxDailyBreakCtrl.text =
              '${d['max_daily_break_minutes'] ?? 60}';
          _geofenceLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _geofenceLoading = false);
    }
  }

  Future<void> _detectOfficeLocation() async {
    setState(() => _detectingOfficeLocation = true);
    try {
      final pos = await _getLocation();
      setState(() {
        _officeLatCtrl.text = pos.latitude.toStringAsFixed(7);
        _officeLngCtrl.text = pos.longitude.toStringAsFixed(7);
      });
      _showSnack(
          '📍 Current GPS coordinates detected! Click "Save Geofence & Rules" to apply.',
          AppColors.success);
    } catch (e) {
      _showSnack('Failed to get location: $e', AppColors.error);
    } finally {
      if (mounted) setState(() => _detectingOfficeLocation = false);
    }
  }

  Future<void> _saveGeofenceSettings() async {
    if (_settingsEnforceCheckInWindow &&
        (_settingsCheckInTime == null || _settingsCheckOutTime == null)) {
      _showSnack(
        '⚠️ Please select both Check-In Time and Check-Out Time to enforce the check-in window.',
        AppColors.warning,
      );
      return;
    }
    if (_settingsCheckoutMode == 'auto' &&
        (_settingsCheckInTime == null || _settingsCheckOutTime == null)) {
      _showSnack(
        '⚠️ Please select both Check-In Time and Check-Out Time to enable Auto Mode.',
        AppColors.warning,
      );
      return;
    }
    if (_settingsCheckInTime != null && _settingsCheckOutTime != null) {
      final inMins =
          _settingsCheckInTime!.hour * 60 + _settingsCheckInTime!.minute;
      final outMins =
          _settingsCheckOutTime!.hour * 60 + _settingsCheckOutTime!.minute;
      if (outMins <= inMins) {
        _showSnack(
          '⚠️ Check-Out Time must be later than Check-In Time.',
          AppColors.warning,
        );
        return;
      }
    }

    setState(() => _geofenceSaving = true);
    try {
      final payload = {
        'office_latitude': double.tryParse(_officeLatCtrl.text.trim()),
        'office_longitude': double.tryParse(_officeLngCtrl.text.trim()),
        'allowed_attendance_radius':
            int.tryParse(_officeRadiusCtrl.text.trim()) ?? 100,
        'enable_in_office_attendance': _enableInOffice,
        'enable_remote_attendance': _enableRemote,
        'enable_daily_performance': _enableDailyPerformance,
        'checkout_mode': _settingsCheckoutMode,
        'enforce_check_in_window': _settingsEnforceCheckInWindow,
        'check_in_time': _formatTimeForApi(_settingsCheckInTime),
        'check_out_time': _formatTimeForApi(_settingsCheckOutTime),
        'overtime_enabled': _settingsOvertimeEnabled,
        'overtime_policy_mode': _settingsOvertimePolicyMode,
        'overtime_checkin_grace_minutes':
            int.tryParse(_overtimeCheckInGraceCtrl.text.trim()) ?? 10,
        'overtime_grace_minutes':
            int.tryParse(_overtimeGraceCtrl.text.trim()) ?? 10,
        'deduct_breaks_from_overtime': _settingsDeductBreaksFromOvertime,
        'require_overtime_approval': _settingsRequireOvertimeApproval,
        'max_daily_break_minutes':
            int.tryParse(_maxDailyBreakCtrl.text.trim()) ?? 60,
        'max_free_corrections_per_month':
            int.tryParse(_maxFreeCorrectionsCtrl.text.trim()) ?? 2,
        'correction_penalty_points':
            double.tryParse(_correctionPenaltyCtrl.text.trim()) ?? 0.5,
        'count_rejected_corrections': _countRejectedCorrections,
      };
      await ApiService().patch(
        '${AppConstants.organizationBase}/settings/',
        data: payload,
      );
      ref.read(orgSettingsProvider.notifier).loadSettings();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                Icon(Iconsax.tick_circle, color: Colors.white, size: 18),
                SizedBox(width: 10),
                Text('Office Geofence & Attendance Rules saved!'),
              ],
            ),
            backgroundColor: AppColors.success,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error saving: ${ApiService.getErrorMessage(e)}'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _geofenceSaving = false);
    }
  }

  Future<void> _submitCorrectionRequest({
    required String date,
    required String? checkIn,
    required String? checkOut,
    required String reason,
  }) async {
    try {
      await ApiService().post(
        '${AppConstants.attendanceBase}/correction-requests/',
        data: {
          'requested_date': date,
          if (checkIn != null && checkIn.isNotEmpty)
            'requested_check_in': checkIn,
          if (checkOut != null && checkOut.isNotEmpty)
            'requested_check_out': checkOut,
          'reason': reason,
        },
      );
      _showSnack('Correction request submitted!', AppColors.success);
      _loadMyCorrectionRequests();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<void> _actionCorrectionRequest(
      int id, String action, String adminNote) async {
    try {
      await ApiService().patch(
        '${AppConstants.attendanceBase}/correction-requests/$id/action/',
        data: {'status': action, 'admin_note': adminNote},
      );
      _showSnack('Request $action!', AppColors.success);
      _loadPendingCorrections();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Map<String, dynamic> _computeLocalMonthlyCorrectionStats(
      int nepaliYear, int nepaliMonth) {
    final orgSettings = ref.read(orgSettingsProvider);
    final maxFree = orgSettings.maxFreeCorrectionsPerMonth;
    final penalty = orgSettings.correctionPenaltyPoints;
    final countRejected = orgSettings.countRejectedCorrections;
    final monthPrefix =
        '$nepaliYear-${nepaliMonth.toString().padLeft(2, '0')}-';

    int count = 0;
    for (final req in _myCorrectionRequests) {
      if (req is! Map) {
        continue;
      }
      final reqDate = (req['requested_date'] ?? '').toString();
      final status = (req['status'] ?? 'pending').toString().toLowerCase();
      if (!reqDate.startsWith(monthPrefix)) {
        continue;
      }
      if (!countRejected && status == 'rejected') {
        continue;
      }
      count++;
    }

    final willExceedOnNext = count >= maxFree;
    final exceedsLimit = count > maxFree;
    final excessCount = (count - maxFree) > 0 ? (count - maxFree) : 0;
    final nextExcessCount =
        ((count + 1) - maxFree) > 0 ? ((count + 1) - maxFree) : 0;

    return {
      'nepali_year': nepaliYear,
      'nepali_month': nepaliMonth,
      'count': count,
      'max_free': maxFree,
      'will_exceed_on_next': willExceedOnNext,
      'exceeds_limit': exceedsLimit,
      'excess_count': excessCount,
      'penalty_per_extra': penalty,
      'estimated_penalty':
          double.parse((excessCount * penalty).toStringAsFixed(2)),
      'next_estimated_penalty':
          double.parse((nextExcessCount * penalty).toStringAsFixed(2)),
    };
  }

  Future<Map<String, dynamic>> _fetchMonthlyCorrectionStats(
      int nepaliYear, int nepaliMonth) async {
    try {
      final res = await ApiService().get(
        '${AppConstants.attendanceBase}/correction-requests/monthly-summary/?nepali_year=$nepaliYear&nepali_month=$nepaliMonth',
      );
      if (res.data is Map<String, dynamic>) {
        return res.data as Map<String, dynamic>;
      }
      if (res.data is Map) {
        return Map<String, dynamic>.from(res.data as Map);
      }
    } catch (_) {}
    return _computeLocalMonthlyCorrectionStats(nepaliYear, nepaliMonth);
  }

  Future<bool> _showMultipleCorrectionWarningDialog(
      Map<String, dynamic> stats) async {
    final count = (stats['count'] as num?)?.toInt() ?? 0;
    final maxFree = (stats['max_free'] as num?)?.toInt() ?? 2;
    final nextPenalty =
        (stats['next_estimated_penalty'] as num?)?.toDouble() ?? 0.0;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) => AlertDialog(
        backgroundColor: dCtx.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: AppColors.warning.withValues(alpha: 0.45)),
        ),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
        contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Iconsax.warning_2,
                  color: AppColors.warning, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Performance Drop Warning',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: dCtx.textPrimary,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'You have already submitted $count attendance correction request(s) in this Nepali month (free limit: $maxFree).',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: dCtx.textPrimary,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.error.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border:
                      Border.all(color: AppColors.error.withValues(alpha: 0.3)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Iconsax.trend_down,
                        color: AppColors.error, size: 18),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Multiple attendance corrections will decrease your performance score and are flagged for administrator review.',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.error,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: dCtx.card,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: dCtx.border),
                    ),
                    child: Text(
                      'This Month: $count used',
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: dCtx.card,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: dCtx.border),
                    ),
                    child: Text(
                      'Free Limit: $maxFree',
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Request #${count + 1}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.warning,
                      ),
                    ),
                  ),
                  if (nextPenalty > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.error.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Est. Impact: -$nextPenalty pts',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: AppColors.error,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text(
              'Cancel',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.warning,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            onPressed: () => Navigator.pop(dCtx, true),
            icon: const Icon(Iconsax.send_1, size: 16),
            label: const Text(
              'Submit Anyway',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  void _showCorrectionRequestSheet(
      {String? initialDate, String? initialCheckIn, String? initialCheckOut}) {
    final todayNow = NepaliDateTime.now();
    final defaultDateStr = initialDate ??
        '${todayNow.year}-${todayNow.month.toString().padLeft(2, '0')}-${todayNow.day.toString().padLeft(2, '0')}';
    final dateCtrl = TextEditingController(text: defaultDateStr);
    final checkInCtrl = TextEditingController(text: initialCheckIn ?? '');
    final checkOutCtrl = TextEditingController(text: initialCheckOut ?? '');
    final reasonCtrl = TextEditingController();
    final isMobile = MediaQuery.of(context).size.width < 600;
    bool checkingStats = false;

    final maxCorrectionDate =
        NepaliDateTime(todayNow.year, todayNow.month, todayNow.day);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 600),
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final parsedForStats =
              parseNepaliDateString(dateCtrl.text) ?? todayNow;
          final liveStats = _computeLocalMonthlyCorrectionStats(
            parsedForStats.year,
            parsedForStats.month,
          );
          final usedCount = (liveStats['count'] as num?)?.toInt() ?? 0;
          final maxFree = (liveStats['max_free'] as num?)?.toInt() ?? 2;
          final willExceed = liveStats['will_exceed_on_next'] == true;

          return Padding(
            padding: EdgeInsets.fromLTRB(
              isMobile ? 18 : 24,
              20,
              isMobile ? 18 : 24,
              MediaQuery.of(ctx).viewInsets.bottom + 24,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Iconsax.calendar_edit,
                            color: AppColors.primary, size: 20),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Request Attendance Correction',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: context.textPrimary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                          icon: const Icon(Iconsax.close_circle, size: 20),
                          onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Submit a request if you missed clocking in/out due to technical or network issues.',
                    style:
                        TextStyle(color: AppColors.textSecondary, fontSize: 12),
                  ),
                  const SizedBox(height: 12),

                  // Live Monthly Correction Usage Banner
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: (willExceed
                              ? AppColors.warning
                              : AppColors.primary)
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (willExceed
                                ? AppColors.warning
                                : AppColors.primary)
                            .withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          willExceed ? Iconsax.warning_2 : Iconsax.info_circle,
                          size: 17,
                          color: willExceed
                              ? AppColors.warning
                              : AppColors.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            willExceed
                                ? 'Monthly free limit reached ($usedCount/$maxFree used). Submitting another correction will decrease your performance score.'
                                : 'Corrections used this month: $usedCount / $maxFree free (multiple corrections above $maxFree reduce performance).',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: willExceed
                                  ? AppColors.warning
                                  : context.textPrimary,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),
                  NepaliDateFormField(
                    controller: dateCtrl,
                    labelText: 'Target Date (B.S.) *',
                    prefixIcon: Iconsax.calendar_1,
                    isRequired: true,
                    maxDate: maxCorrectionDate,
                    onChanged: (_) => setSheetState(() {}),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: checkInCtrl,
                          readOnly: true,
                          decoration: const InputDecoration(
                            labelText: 'Check-In Time',
                            hintText: 'e.g. 10:00 AM',
                            prefixIcon: Icon(Iconsax.login, size: 18),
                            suffixIcon: Icon(Iconsax.clock, size: 16),
                          ),
                          onTap: () async {
                            final picked = await showTimePicker(
                              context: ctx,
                              initialTime: const TimeOfDay(hour: 10, minute: 0),
                            );
                            if (picked != null) {
                              checkInCtrl.text =
                                  '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}:00';
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: checkOutCtrl,
                          readOnly: true,
                          decoration: const InputDecoration(
                            labelText: 'Check-Out Time',
                            hintText: 'e.g. 05:30 PM (17:30)',
                            prefixIcon: Icon(Iconsax.logout, size: 18),
                            suffixIcon: Icon(Iconsax.clock, size: 16),
                          ),
                          onTap: () async {
                            final picked = await showTimePicker(
                              context: ctx,
                              initialTime:
                                  const TimeOfDay(hour: 17, minute: 30),
                            );
                            if (picked != null) {
                              checkOutCtrl.text =
                                  '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}:00';
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Reason & Remarks *',
                      hintText:
                          'Explain why attendance was missed or requires correction...',
                      prefixIcon: Icon(Iconsax.note_text, size: 18),
                    ),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(double.infinity, 46),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: checkingStats
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Iconsax.send_1, size: 18),
                    label: Text(
                      checkingStats
                          ? 'Checking monthly limit...'
                          : 'Submit Correction Request',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    onPressed: checkingStats
                        ? null
                        : () async {
                            if (dateCtrl.text.trim().isEmpty ||
                                reasonCtrl.text.trim().isEmpty) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(
                                    content:
                                        Text('Date and Reason are required.'),
                                    backgroundColor: AppColors.error),
                              );
                              return;
                            }
                            final parsedDate =
                                parseNepaliDateString(dateCtrl.text);
                            if (parsedDate == null) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(
                                    content: Text(
                                        'Please enter a valid Nepali date (YYYY-MM-DD).'),
                                    backgroundColor: AppColors.error),
                              );
                              return;
                            }
                            if (parsedDate.isAfter(maxCorrectionDate)) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(
                                    content: Text(
                                        'Attendance correction cannot be requested for a future date.'),
                                    backgroundColor: AppColors.error),
                              );
                              return;
                            }
                            String inVal = checkInCtrl.text.trim();
                            String outVal = checkOutCtrl.text.trim();

                            // Smart auto-normalization if user typed 12-hour format manually
                            if (inVal.isNotEmpty && outVal.isNotEmpty) {
                              try {
                                final inParts =
                                    inVal.split(':').map(int.parse).toList();
                                final outParts =
                                    outVal.split(':').map(int.parse).toList();
                                if (outParts[0] < inParts[0] &&
                                    outParts[0] < 12 &&
                                    inParts[0] >= 8) {
                                  outVal =
                                      '${(outParts[0] + 12).toString().padLeft(2, '0')}:${outParts.length > 1 ? outParts[1].toString().padLeft(2, '0') : '00'}:00';
                                }
                              } catch (_) {}
                            }

                            setSheetState(() => checkingStats = true);
                            final stats = await _fetchMonthlyCorrectionStats(
                              parsedDate.year,
                              parsedDate.month,
                            );
                            if (ctx.mounted) {
                              setSheetState(() => checkingStats = false);
                            }

                            if (stats['will_exceed_on_next'] == true) {
                              final proceed =
                                  await _showMultipleCorrectionWarningDialog(
                                      stats);
                              if (!proceed) {
                                return;
                              }
                            }

                            if (ctx.mounted) {
                              Navigator.pop(ctx);
                            }
                            _submitCorrectionRequest(
                              date: formatNepaliDate(parsedDate),
                              checkIn: inVal,
                              checkOut: outVal,
                              reason: reasonCtrl.text.trim(),
                            );
                          },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showSetRemoteLocationDialog(
    int employeeId,
    String employeeName, {
    double? initialLat,
    double? initialLng,
    String? initialFromDate,
    String? initialToDate,
  }) async {
    final latCtrl = TextEditingController(
      text: (initialLat != null && initialLat != 0.0)
          ? initialLat.toString()
          : '',
    );
    final lngCtrl = TextEditingController(
      text: (initialLng != null && initialLng != 0.0)
          ? initialLng.toString()
          : '',
    );
    NepaliDateTime? fromDate = parseNepaliDateString(initialFromDate);
    NepaliDateTime? toDate = parseNepaliDateString(initialToDate);
    final formKey = GlobalKey<FormState>();
    bool fetchingGps = false;
    String? dateError;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Iconsax.location,
                      color: AppColors.primary, size: 20),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Set Remote GPS Location',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Configure approved remote work coordinates for $employeeName. Remote attendance will be strictly verified within a 50m radius of these coordinates.',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 16),

                    // Fetch Current Device GPS Button
                    OutlinedButton.icon(
                      onPressed: fetchingGps
                          ? null
                          : () async {
                              setDialogState(() => fetchingGps = true);
                              try {
                                final pos = await _getLocation();
                                latCtrl.text = pos.latitude.toString();
                                lngCtrl.text = pos.longitude.toString();
                              } catch (e) {
                                _showSnack(
                                    e.toString().replaceAll('Exception: ', ''),
                                    AppColors.error);
                              } finally {
                                setDialogState(() => fetchingGps = false);
                              }
                            },
                      icon: fetchingGps
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: AppColors.primary),
                            )
                          : const Icon(Iconsax.gps, size: 16),
                      label: Text(fetchingGps
                          ? 'Fetching GPS...'
                          : 'Auto-Fill Current Device GPS'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.primary,
                        side: const BorderSide(color: AppColors.primary),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Latitude Field
                    TextFormField(
                      controller: latCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true, signed: true),
                      decoration: InputDecoration(
                        labelText: 'Latitude *',
                        hintText: 'e.g. 27.717245',
                        prefixIcon: const Icon(Iconsax.location, size: 18),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      validator: (val) {
                        if (val == null || val.trim().isEmpty) {
                          return 'Latitude is required';
                        }
                        final num = double.tryParse(val.trim());
                        if (num == null || num < -90 || num > 90) {
                          return 'Enter a valid latitude (-90 to 90)';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),

                    // Longitude Field
                    TextFormField(
                      controller: lngCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true, signed: true),
                      decoration: InputDecoration(
                        labelText: 'Longitude *',
                        hintText: 'e.g. 85.324060',
                        prefixIcon: const Icon(Iconsax.location, size: 18),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      validator: (val) {
                        if (val == null || val.trim().isEmpty) {
                          return 'Longitude is required';
                        }
                        final num = double.tryParse(val.trim());
                        if (num == null || num < -180 || num > 180) {
                          return 'Enter a valid longitude (-180 to 180)';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Active Date Window (Optional)',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary),
                        ),
                        if (fromDate != null || toDate != null)
                          TextButton(
                            onPressed: () => setDialogState(() {
                              fromDate = null;
                              toDate = null;
                              dateError = null;
                            }),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Make Permanent',
                                style: TextStyle(fontSize: 11.5)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () async {
                              final now = NepaliDateTime.now();
                              final today =
                                  NepaliDateTime(now.year, now.month, now.day);
                              final picked = await showNepaliDatePickerDialog(
                                context: ctx,
                                title: 'WFH From Date (B.S.)',
                                initial: fromDate ?? today,
                              );
                              if (picked != null) {
                                setDialogState(() {
                                  fromDate = NepaliDateTime(
                                      picked.year, picked.month, picked.day);
                                  if (toDate == null ||
                                      toDate!.isBefore(fromDate!)) {
                                    toDate = fromDate;
                                  }
                                  dateError = null;
                                });
                              }
                            },
                            child: InputDecorator(
                              decoration: InputDecoration(
                                labelText: 'From (B.S.)',
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                              ),
                              child: Text(
                                fromDate != null
                                    ? formatNepaliDate(fromDate!)
                                    : 'Permanent',
                                style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () async {
                              final now = NepaliDateTime.now();
                              final today =
                                  NepaliDateTime(now.year, now.month, now.day);
                              final minD = fromDate ?? today;
                              final picked = await showNepaliDatePickerDialog(
                                context: ctx,
                                title: 'WFH To Date (B.S.)',
                                initial: toDate ?? minD,
                                minDate: minD,
                              );
                              if (picked != null) {
                                setDialogState(() {
                                  toDate = NepaliDateTime(
                                      picked.year, picked.month, picked.day);
                                  fromDate ??= today;
                                  dateError = null;
                                });
                              }
                            },
                            child: InputDecorator(
                              decoration: InputDecoration(
                                labelText: 'To (B.S.)',
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                              ),
                              child: Text(
                                toDate != null
                                    ? formatNepaliDate(toDate!)
                                    : 'Permanent',
                                style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (dateError != null) ...[
                      const SizedBox(height: 6),
                      Text(dateError!,
                          style: const TextStyle(
                              fontSize: 11.5, color: AppColors.error)),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  if (!formKey.currentState!.validate()) return;
                  if ((fromDate != null && toDate == null) ||
                      (toDate != null && fromDate == null)) {
                    setDialogState(() => dateError =
                        'Select both From and To dates, or clear both for permanent WFH.');
                    return;
                  }
                  if (fromDate != null &&
                      toDate != null &&
                      toDate!.isBefore(fromDate!)) {
                    setDialogState(() =>
                        dateError = 'To Date cannot be earlier than From Date.');
                    return;
                  }
                  final lat = double.parse(latCtrl.text.trim());
                  final lng = double.parse(lngCtrl.text.trim());
                  final payload = <String, dynamic>{
                    'latitude': lat,
                    'longitude': lng,
                    'from_date':
                        fromDate != null ? formatNepaliDate(fromDate!) : null,
                    'to_date':
                        toDate != null ? formatNepaliDate(toDate!) : null,
                  };
                  Navigator.pop(ctx);

                  try {
                    await ApiService().post(
                      '${AppConstants.attendanceBase}/remote-work-permission/set/$employeeId/',
                      data: payload,
                    );
                    _showSnack('Remote work permission saved for $employeeName!',
                        AppColors.success);
                    _loadRemoteList();
                  } catch (e) {
                    _showSnack(
                        ApiService.getErrorMessage(e), AppColors.error);
                  }
                },
                icon: const Icon(Iconsax.tick_circle,
                    size: 16, color: Colors.white),
                label: const Text('Save Coordinates',
                    style: TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.white)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _removeRemoteLocation(int employeeId) async {
    try {
      await ApiService().delete(
        '${AppConstants.attendanceBase}/remote-work-permission/set/$employeeId/',
      );
      _showSnack('Remote access revoked', AppColors.success);
      _loadRemoteList();
    } catch (e) {
      _showSnack(ApiService.getErrorMessage(e), AppColors.error);
    }
  }

  Future<Position> _getLocation() async {
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) throw Exception('Location services are disabled.');

    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied) {
        throw Exception('Location permission denied.');
      }
    }
    if (perm == LocationPermission.deniedForever) {
      throw Exception(
          'Location permission permanently denied. Please enable it in browser/system settings.');
    }
    return await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
      timeLimit: const Duration(seconds: 10),
    );
  }

  Future<void> _checkIn() async {
    // Cancel any running auto-attendance countdown before manual Check-In
    _cancelPendingAutoTimer();

    // Guard: prevent double-tap or re-entry while a request is in flight
    if (_isLoading || _isCheckedIn) {
      if (_isCheckedIn) {
        _showSnack('⚠️ You are already checked in. Please check out first.',
            AppColors.warning);
      }
      return;
    }

    // Refresh shift window check before opening camera if previously outside window
    if (_enforceCheckInWindow && !_isWithinCheckInWindow) {
      await _loadTodayStatus();
      if (!mounted) return;
      if (_enforceCheckInWindow && !_isWithinCheckInWindow) {
        _showSnack(
          '⚠️ ${_checkInWindowMessage ?? 'Check-in is currently outside the configured shift window.'}',
          AppColors.warning,
        );
        return;
      }
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Check In'),
        content:
            const Text('Ready to capture verification selfie and clock in?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
            child: const Text('Proceed', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final ImagePicker picker = ImagePicker();
      final XFile? image = await picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 50,
      );

      if (image == null) {
        setState(() => _isLoading = false);
        return;
      }

      final pos = await _getLocation();
      final formData = FormData.fromMap({
        'latitude': pos.latitude.toString(),
        'longitude': pos.longitude.toString(),
        'photo': MultipartFile.fromBytes(await image.readAsBytes(),
            filename: 'checkin.jpg'),
      });

      final res = await ApiService().uploadFile(AppConstants.checkIn, formData);
      if (!mounted) return;
      setState(() {
        _isCheckedIn = true;
        _checkInTime = res.data['check_in_time']?.toString();
        _elapsedSecondsToday = _completedSecondsToday;
        _statusFetchedAt = DateTime.now();
        _lastAction = 'Checked in at $_checkInTime';
      });
      _showSnack('Checked in successfully!', AppColors.success);
      await _loadTodayStatus();
      await _loadStats();
      await _loadDailyHistory();
    } catch (e) {
      if (!mounted) return;
      final msg = ApiService.getErrorMessage(e);
      if (msg.toLowerCase().contains('cannot check in again') ||
          msg.toLowerCase().contains('without checking out')) {
        // Server says already checked in — sync the UI state to reflect reality
        setState(() => _isCheckedIn = true);
        _showSnack('⚠️ You are already checked in. Please check out first.',
            AppColors.warning);
        await _loadTodayStatus();
      } else if (msg.toLowerCase().contains('shift window') ||
          msg.toLowerCase().contains('only allowed between')) {
        _showSnack('⚠️ $msg', AppColors.warning);
        await _loadTodayStatus();
      } else if (msg.toLowerCase().contains('expired') ||
          msg.toLowerCase().contains('scheduled')) {
        _showSnack('⚠️ $msg', AppColors.warning);
        await _loadMyRemoteStatus();
      } else if (msg.toLowerCase().contains('50m radius') ||
          msg.toLowerCase().contains('remote work location')) {
        _showSnack(
          '⚠️ You are outside the approved 50m radius of your remote work location. Move within range or tap "Update WFH" to request new coordinates.',
          AppColors.warning,
        );
      } else if (msg.toLowerCase().contains('not within the office radius')) {
        _showSnack(
          '⚠️ You must be within the office GPS geofence. Request remote permission from your admin if working remotely.',
          AppColors.warning,
        );
      } else {
        _showSnack(msg, AppColors.error);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _checkOut() async {
    _cancelPendingAutoTimer();
    if (_isLoading || !_isCheckedIn) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Check Out'),
        content: const Text('Confirm you want to clock out for today?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Check Out', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final ImagePicker picker = ImagePicker();
      final XFile? image = await picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 50,
      );

      if (image == null) {
        setState(() => _isLoading = false);
        return;
      }

      final pos = await _getLocation();
      final formData = FormData.fromMap({
        'latitude': pos.latitude.toString(),
        'longitude': pos.longitude.toString(),
        'photo': MultipartFile.fromBytes(await image.readAsBytes(),
            filename: 'checkout.jpg'),
      });

      final res =
          await ApiService().uploadFile(AppConstants.checkOut, formData);
      if (!mounted) return;
      final isOt = res.data['is_overtime'] == true;
      final otLabel = (res.data['overtime_label'] ?? '').toString();
      final otMins = ((res.data['overtime_minutes'] ?? 0) as num).toInt();
      final eligibleOtMins =
          ((res.data['eligible_overtime_minutes'] ?? 0) as num).toInt();
      final canRequestOt = res.data['can_request_overtime'] == true;
      setState(() {
        _isCheckedIn = false;
        _hasCheckedOutToday = true;
        _checkInTime = null;
        if (eligibleOtMins > 0) {
          _eligibleOvertimeMinutesToday = eligibleOtMins;
        }
        _lastAction = isOt && otLabel.isNotEmpty
            ? 'Checked out at ${res.data['check_out_time']} (Overtime: $otLabel)'
            : 'Checked out at ${res.data['check_out_time']}';
      });
      _showCheckOutResultSnack(
        isAuto: false,
        otMins: otMins,
        otLabel: otLabel,
        eligibleOtMins: eligibleOtMins,
        canRequestOt: canRequestOt,
      );
      await _loadTodayStatus();
      await _loadStats();
      await _loadDailyHistory();
    } catch (e) {
      if (!mounted) return;
      final msg = ApiService.getErrorMessage(e);
      if (msg.toLowerCase().contains('automatically checked out')) {
        _showSnack('ℹ️ $msg', AppColors.primary);
        await _loadTodayStatus();
        await _loadStats();
        await _loadDailyHistory();
      } else if (msg.toLowerCase().contains('expired') ||
          msg.toLowerCase().contains('scheduled')) {
        _showSnack('⚠️ $msg', AppColors.warning);
        await _loadMyRemoteStatus();
      } else if (msg.toLowerCase().contains('50m radius') ||
          msg.toLowerCase().contains('remote work location')) {
        _showSnack(
          '⚠️ You are outside the approved 50m radius of your remote work location to check out.',
          AppColors.warning,
        );
      } else if (msg.toLowerCase().contains('not within the office radius')) {
        _showSnack(
          '⚠️ You need to be within office geofence to check out or have approved remote status.',
          AppColors.warning,
        );
      } else {
        _showSnack(msg, AppColors.error);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String msg, Color color) {
    if (!mounted) return;
    final cleanMsg = msg.replaceFirst(RegExp(r'^[✅❌]\s*'), '');
    final icon = color == AppColors.success
        ? Iconsax.verify
        : (color == AppColors.error ? Iconsax.slash : Iconsax.info_circle);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Row(
        children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(cleanMsg)),
        ],
      ),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  Future<void> _setOfficeLocation() async {
    setState(() => _isLoading = true);
    try {
      final pos = await _getLocation();
      await ApiService().post('/api/organization/address/set/', data: {
        'latitude': pos.latitude,
        'longitude': pos.longitude,
      });
      // Also update the geofence settings controllers so the fields auto-populate
      if (mounted) {
        setState(() {
          _officeLatCtrl.text = pos.latitude.toStringAsFixed(7);
          _officeLngCtrl.text = pos.longitude.toStringAsFixed(7);
        });
      }
      _showSnack('Office Location geofence configured successfully!',
          AppColors.success);
      // Reload settings from server to ensure full sync
      await _loadGeofenceSettings();
    } catch (e) {
      _showSnack(
          'Failed to set office location: ${ApiService.getErrorMessage(e)}',
          AppColors.error);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(nepaliDateProvider, (_, __) => _loadAll());
    ref.listen(currentUserProvider, (prev, next) {
      if (next != null &&
          (prev == null ||
              prev.employeeId != next.employeeId ||
              prev.canManage != next.canManage)) {
        _loadAll();
      }
    });
    final isAdmin = ref.watch(currentUserProvider)?.canManage ?? false;
    final isDark = context.isDark;
    final isMobile = MediaQuery.of(context).size.width < 768;

    return Scaffold(
      backgroundColor: context.bg,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
              horizontal: isMobile ? 12 : 24, vertical: 16),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Top Header Card ──────────────────────────────────────────
                LayoutBuilder(
                  builder: (context, headerConstraints) {
                    final isNarrowHeader = headerConstraints.maxWidth < 680;
                    return Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(isNarrowHeader ? 14 : 20),
                  decoration: BoxDecoration(
                    color: context.surface,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: context.border),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black
                            .withValues(alpha: isDark ? 0.25 : 0.04),
                        blurRadius: 18,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: isNarrowHeader
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981)
                                        .withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: const Icon(Iconsax.clock,
                                      color: Color(0xFF10B981), size: 24),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        spacing: 8,
                                        runSpacing: 4,
                                        children: [
                                          Text(
                                            'Attendance & Geofencing',
                                            style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: -0.4,
                                              color: context.textPrimary,
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: (isAdmin
                                                      ? AppColors.primary
                                                      : (_isCheckedIn
                                                          ? AppColors.success
                                                          : const Color(0xFFF59E0B)))
                                                  .withValues(alpha: 0.12),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              isAdmin
                                                  ? '● Admin Console'
                                                  : (_isCheckedIn
                                                      ? '● Checked In'
                                                      : '● Not Checked In'),
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                                color: isAdmin
                                                    ? AppColors.primary
                                                    : (_isCheckedIn
                                                        ? AppColors.success
                                                        : const Color(0xFFF59E0B)),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      const Text(
                                        'High-accuracy GPS verification & daily worklogs',
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textSecondary),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Wrap(
                              alignment: WrapAlignment.end,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (!isAdmin)
                                  Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: () =>
                                          _showLateArrivalRequestSheet(),
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF8B5CF6)
                                              .withValues(alpha: 0.1),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                              color: const Color(0xFF8B5CF6),
                                              width: 1.2),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Iconsax.timer_pause,
                                                size: 15,
                                                color: Color(0xFF8B5CF6)),
                                            SizedBox(width: 6),
                                            Text(
                                              'Late Arrival',
                                              style: TextStyle(
                                                color: Color(0xFF8B5CF6),
                                                fontWeight: FontWeight.w700,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                if (!isAdmin &&
                                    _overtimeEnabled &&
                                    _requireOvertimeApproval)
                                  Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: () => _showOvertimeRequestSheet(),
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF59E0B)
                                              .withValues(alpha: 0.1),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                              color: const Color(0xFFF59E0B),
                                              width: 1.2),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Iconsax.clock,
                                                size: 15,
                                                color: Color(0xFFF59E0B)),
                                            SizedBox(width: 6),
                                            Text(
                                              'Request Overtime',
                                              style: TextStyle(
                                                color: Color(0xFFF59E0B),
                                                fontWeight: FontWeight.w700,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                if (!isAdmin)
                                  Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: () => _showCorrectionRequestSheet(),
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: AppColors.primary
                                              .withValues(alpha: 0.1),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                              color: AppColors.primary,
                                              width: 1.2),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Iconsax.calendar_edit,
                                                size: 15,
                                                color: AppColors.primary),
                                            SizedBox(width: 6),
                                            Text(
                                              'Correction Request',
                                              style: TextStyle(
                                                color: AppColors.primary,
                                                fontWeight: FontWeight.w700,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                if (!isAdmin)
                                  Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: _downloadingReport
                                          ? null
                                          : _downloadMyMonthlyAttendance,
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: AppColors.success
                                              .withValues(alpha: 0.1),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                              color: AppColors.success,
                                              width: 1.2),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            _downloadingReport
                                                ? const SizedBox(
                                                    width: 14,
                                                    height: 14,
                                                    child:
                                                        CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color: AppColors.success,
                                                    ),
                                                  )
                                                : const Icon(
                                                    Iconsax.document_download,
                                                    size: 15,
                                                    color: AppColors.success),
                                            const SizedBox(width: 6),
                                            const Text(
                                              'Download CSV',
                                              style: TextStyle(
                                                color: AppColors.success,
                                                fontWeight: FontWeight.w700,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                if (isAdmin)
                                  Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: _isLoading
                                          ? null
                                          : _setOfficeLocation,
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: context.card,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border:
                                              Border.all(color: context.border),
                                        ),
                                        child: const Icon(Iconsax.location_add,
                                            size: 18),
                                      ),
                                    ),
                                  ),
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    onTap: _loadAll,
                                    borderRadius: BorderRadius.circular(12),
                                    child: Container(
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: context.card,
                                        borderRadius: BorderRadius.circular(12),
                                        border:
                                            Border.all(color: context.border),
                                      ),
                                      child:
                                          const Icon(Iconsax.refresh, size: 18),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFF10B981)
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: const Icon(Iconsax.clock,
                                  color: Color(0xFF10B981), size: 24),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: [
                                      Text(
                                        'Attendance & Geofencing',
                                        style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.4,
                                          color: context.textPrimary,
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: (isAdmin
                                                  ? AppColors.primary
                                                  : (_isCheckedIn
                                                      ? AppColors.success
                                                      : const Color(0xFFF59E0B)))
                                              .withValues(alpha: 0.12),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          isAdmin
                                              ? '● Admin Console'
                                              : (_isCheckedIn
                                                  ? '● Checked In'
                                                  : '● Not Checked In'),
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: isAdmin
                                                ? AppColors.primary
                                                : (_isCheckedIn
                                                    ? AppColors.success
                                                    : const Color(0xFFF59E0B)),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  const Text(
                                    'High-accuracy GPS verification & daily worklogs',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: AppColors.textSecondary),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 16),
                            if (!isAdmin) ...[
                              Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  onTap: _downloadingReport
                                      ? null
                                      : _downloadMyMonthlyAttendance,
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: AppColors.success
                                          .withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                          color: AppColors.success, width: 1.2),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _downloadingReport
                                            ? const SizedBox(
                                                width: 15,
                                                height: 15,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: AppColors.success,
                                                ),
                                              )
                                            : const Icon(
                                                Iconsax.document_download,
                                                size: 16,
                                                color: AppColors.success),
                                        const SizedBox(width: 8),
                                        const Text(
                                          'Download CSV',
                                          style: TextStyle(
                                            color: AppColors.success,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  onTap: () => _showLateArrivalRequestSheet(),
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF8B5CF6)
                                          .withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                          color: const Color(0xFF8B5CF6),
                                          width: 1.2),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Iconsax.timer_pause,
                                            size: 16,
                                            color: Color(0xFF8B5CF6)),
                                        SizedBox(width: 8),
                                        Text(
                                          'Late Arrival',
                                          style: TextStyle(
                                            color: Color(0xFF8B5CF6),
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (_overtimeEnabled &&
                                  _requireOvertimeApproval) ...[
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    onTap: () => _showOvertimeRequestSheet(),
                                    borderRadius: BorderRadius.circular(12),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFF59E0B)
                                            .withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                            color: const Color(0xFFF59E0B),
                                            width: 1.2),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Iconsax.clock,
                                              size: 16,
                                              color: Color(0xFFF59E0B)),
                                          SizedBox(width: 8),
                                          Text(
                                            'Request Overtime',
                                            style: TextStyle(
                                              color: Color(0xFFF59E0B),
                                              fontWeight: FontWeight.w700,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  onTap: () => _showCorrectionRequestSheet(),
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: AppColors.primary
                                          .withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                          color: AppColors.primary, width: 1.2),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Iconsax.calendar_edit,
                                            size: 16, color: AppColors.primary),
                                        SizedBox(width: 8),
                                        Text(
                                          'Correction Request',
                                          style: TextStyle(
                                            color: AppColors.primary,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            if (isAdmin) ...[
                              Container(
                                decoration: BoxDecoration(
                                  color: context.card,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: context.border),
                                ),
                                child: IconButton(
                                  icon: const Icon(Iconsax.location_add,
                                      size: 20),
                                  tooltip:
                                      'Set Office Coordinates to Current GPS',
                                  onPressed:
                                      _isLoading ? null : _setOfficeLocation,
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Container(
                              decoration: BoxDecoration(
                                color: context.card,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: context.border),
                              ),
                              child: IconButton(
                                icon: const Icon(Iconsax.refresh, size: 20),
                                tooltip: 'Refresh Status',
                                onPressed: _loadAll,
                              ),
                            ),
                          ],
                        ),
                    );
                  },
                ),

                const SizedBox(height: 20),

                // ── Tab Switcher for Admin / Views ───────────────────────────
                if (isAdmin) ...[
                  Container(
                    decoration: BoxDecoration(
                      color: context.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: context.border),
                    ),
                    child: TabBar(
                      controller: _adminTabs,
                      isScrollable: true,
                      onTap: (idx) => setState(() => _selectedAdminTab = idx),
                      indicatorColor: AppColors.primary,
                      labelColor: AppColors.primary,
                      unselectedLabelColor: AppColors.textSecondary,
                      indicatorWeight: 3,
                      labelStyle: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 13.5),
                      tabs: [
                        Tab(text: 'Staff Logs (${_employees.length})'),
                        Tab(
                            text:
                                'Remote Access (${_pendingRemoteRequests.length} Pending)'),
                        Tab(
                            text:
                                'Corrections (${_pendingCorrectionRequests.length})'),
                        Tab(
                            text:
                                'Overtime (${_pendingOvertimeRequests.length})'),
                        Tab(
                            text:
                                'Late Arrivals (${_pendingLateArrivalRequests.length})'),
                        const Tab(text: 'Geofence & Rules'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (_selectedAdminTab == 0)
                    _buildEmployeeGrid()
                  else if (_selectedAdminTab == 1)
                    _buildRemoteAccessTab()
                  else if (_selectedAdminTab == 2)
                    _buildAdminCorrectionTab()
                  else if (_selectedAdminTab == 3)
                    _buildAdminOvertimeTab()
                  else if (_selectedAdminTab == 4)
                    _buildAdminLateArrivalTab()
                  else if (_selectedAdminTab == 5)
                    _buildGeofenceSettingsTab(isMobile),
                ] else
                  _buildCheckInUI(isMobile),

                const SizedBox(height: 80),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCheckInUI(bool isMobile) {
    final Widget checkInHeroCard = Container(
            width: double.infinity,
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: _isCheckedIn
                    ? [const Color(0xFF10B981), const Color(0xFF047857)]
                    : [AppColors.primary, AppColors.primaryDark],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: (_isCheckedIn
                          ? const Color(0xFF10B981)
                          : AppColors.primary)
                      .withValues(alpha: 0.3),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_remoteStatus == 'active' ||
                    _remoteStatus == 'scheduled' ||
                    (_shiftCheckInTime != null && _shiftCheckOutTime != null) ||
                    _overtimeMinutesToday > 0 ||
                    (!_isCheckedIn && _isAutoCheckedOutToday))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (_remoteStatus == 'active' ||
                            _remoteStatus == 'scheduled')
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.35)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _remoteStatus == 'active'
                                      ? Iconsax.home_wifi
                                      : Iconsax.calendar_tick,
                                  color: Colors.white,
                                  size: 14,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _remoteStatus == 'active'
                                      ? (_remoteToDate != null
                                          ? 'WFH Active • ${_remainingWfhHint(_remoteToDate)}'
                                          : 'WFH Active')
                                      : 'WFH Scheduled • Starts ${_formatDate(_remoteFromDate)}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (_shiftCheckInTime != null &&
                            _shiftCheckOutTime != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.3)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _checkoutMode == 'auto'
                                      ? Iconsax.autobrightness
                                      : Iconsax.clock,
                                  color: Colors.white,
                                  size: 13.5,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Shift: ${_formatTime12h(_shiftCheckInTime)} – ${_formatTime12h(_shiftCheckOutTime)}${_checkoutMode == 'auto' ? ' • Auto Mode' : ''}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (_overtimeMinutesToday > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF59E0B),
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.18),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Iconsax.timer_1,
                                    color: Colors.white, size: 14),
                                const SizedBox(width: 5),
                                Text(
                                  'Overtime ${_overtimeLabelToday.isNotEmpty ? _overtimeLabelToday : '+${_overtimeMinutesToday}m OT'}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (!_isCheckedIn && _isAutoCheckedOutToday)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.24),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.4)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Iconsax.autobrightness,
                                    color: Colors.white, size: 13.5),
                                SizedBox(width: 5),
                                Text(
                                  'Auto Checked Out Today',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _isCheckedIn ? Iconsax.tick_circle : Iconsax.clock,
                    color: Colors.white,
                    size: 48,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  _isCheckedIn
                      ? 'Currently Clocked In'
                      : 'Not Clocked In Today',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _isCheckedIn && _checkInTime != null
                      ? 'Check-In recorded at ${_checkInTime!.split('.').first}'
                      : 'Ready to capture selfie verification and verify office geofence',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                  textAlign: TextAlign.center,
                ),
                if (_isCheckedIn)
                  LiveAttendanceTimer(
                    initialSeconds: _elapsedSecondsToday,
                    anchorTime: _statusFetchedAt,
                    heroStyle: true,
                  ),
                if (!_isCheckedIn &&
                    _enforceCheckInWindow &&
                    !_isWithinCheckInWindow)
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: Colors.white.withValues(alpha: 0.28)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Iconsax.lock_1,
                            size: 15, color: Colors.white),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _shiftCheckInTime != null &&
                                    _shiftCheckOutTime != null
                                ? 'Check-in allowed only between ${_formatTime12h(_shiftCheckInTime)} and ${_formatTime12h(_shiftCheckOutTime)}'
                                : (_checkInWindowMessage ??
                                    'Outside allowed check-in window'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 22),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: _isCheckedIn
                        ? const Color(0xFF047857)
                        : AppColors.primary,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 28, vertical: 16),
                    elevation: 4,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                  ),
                  onPressed:
                      _isLoading ? null : (_isCheckedIn ? _checkOut : _checkIn),
                  icon: _isLoading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(_isCheckedIn ? Iconsax.logout : Iconsax.login,
                          size: 20),
                  label: _isLoading
                      ? const Text('Verifying location...',
                          style: TextStyle(fontWeight: FontWeight.bold))
                      : Text(
                          _isCheckedIn
                              ? 'Clock Out Now'
                              : 'Take Selfie & Clock In',
                          style: const TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 15),
                        ),
                ),
              ],
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // KPI Stats Row
        if (_stats != null) ...[
          Row(
            children: [
              Expanded(
                child: _StatBox(
                  'Hours Worked',
                  '${_stats!['total_working_hour']}h',
                  Iconsax.timer_1,
                  AppColors.primary,
                  isMobile,
                ),
              ),
              SizedBox(width: isMobile ? 6 : 12),
              Expanded(
                child: _StatBox(
                  'Days Present',
                  '${_stats!['total_no_of_days_present']} Days',
                  Iconsax.calendar_tick,
                  AppColors.success,
                  isMobile,
                ),
              ),
              SizedBox(width: isMobile ? 6 : 12),
              Expanded(
                child: _StatBox(
                  'Remaining Target',
                  '${_stats!['remaining_working_hour']}h',
                  Iconsax.clock,
                  const Color(0xFFF59E0B),
                  isMobile,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
        ],

        // Interactive Check-In Card (paired side-by-side with Analytics Chart on Web)
        if (kIsWeb)
          LayoutBuilder(
            builder: (context, heroConstraints) {
              final chartCard = AttendanceAnalyticsChart(
                dailyHistory: _dailyHistory,
                shiftCheckInTime: _shiftCheckInTime,
                shiftCheckOutTime: _shiftCheckOutTime,
                isCheckedIn: _isCheckedIn,
                elapsedSecondsToday: _elapsedSecondsToday,
                todayBreakMinutes: _todayBreakMinutes,
                todayWorkActivityMinutes: _todayWorkActivityMinutes,
                overtimeMinutesToday: _overtimeMinutesToday,
              );
              if (heroConstraints.maxWidth >= 860) {
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 5, child: checkInHeroCard),
                      const SizedBox(width: 20),
                      Expanded(flex: 7, child: chartCard),
                    ],
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  checkInHeroCard,
                  const SizedBox(height: 16),
                  chartCard,
                ],
              );
            },
          )
        else
          checkInHeroCard,

          if (_lastAction != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  const Icon(Iconsax.info_circle,
                      size: 18, color: AppColors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _lastAction!,
                      style: TextStyle(
                          color: context.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (_hasRemotePermission != null) ...[
            const SizedBox(height: 12),
            Builder(builder: (context) {
              final isActiveWfh = _remoteStatus == 'active';
              final isScheduledWfh = _remoteStatus == 'scheduled';
              final bannerColor = isActiveWfh
                  ? AppColors.success
                  : (isScheduledWfh
                      ? AppColors.primary
                      : const Color(0xFFF59E0B));
              final bannerIcon = isActiveWfh
                  ? Iconsax.location_tick
                  : (isScheduledWfh
                      ? Iconsax.calendar_tick
                      : Iconsax.location_cross);

              String bannerText;
              if (isActiveWfh) {
                final range = _formatBsRange(_remoteFromDate, _remoteToDate);
                final hint = _remainingWfhHint(_remoteToDate);
                if (range.isNotEmpty) {
                  bannerText =
                      'Remote Work Active • $range ($hint • 50m radius).';
                } else {
                  bannerText = _myRemoteLat != null
                      ? 'Remote Work Active (Permanent) • GPS: ${_myRemoteLat!.toStringAsFixed(4)}, ${_myRemoteLng?.toStringAsFixed(4)} (50m radius).'
                      : 'Remote Work Active (50m radius).';
                }
              } else if (isScheduledWfh) {
                final range = _formatBsRange(_remoteFromDate, _remoteToDate);
                bannerText =
                    'WFH Scheduled • $range (Standard in-office geofencing applies today).';
              } else if (_hasPendingRemoteRequest) {
                final pendingRange = _formatBsRange(
                    _pendingRemoteFromDate, _pendingRemoteToDate);
                bannerText = pendingRange.isNotEmpty
                    ? 'Pending WFH approval • $pendingRange (GPS: ${_pendingRemoteLat?.toStringAsFixed(4) ?? '—'}, ${_pendingRemoteLng?.toStringAsFixed(4) ?? '—'}).'
                    : 'Pending WFH approval at GPS: ${_pendingRemoteLat?.toStringAsFixed(4) ?? '—'}, ${_pendingRemoteLng?.toStringAsFixed(4) ?? '—'}.';
              } else {
                bannerText =
                    'Standard in-office geofencing active (${ref.watch(orgSettingsProvider).allowedAttendanceRadius}m radius).';
              }

              final actionLabel = _hasPendingRemoteRequest
                  ? 'Pending WFH'
                  : (isActiveWfh || isScheduledWfh
                      ? 'Update WFH'
                      : 'Request WFH');

              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: bannerColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: bannerColor.withValues(alpha: 0.3),
                  ),
                ),
                child: isMobile
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(bannerIcon, size: 18, color: bannerColor),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  bannerText,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: bannerColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton.icon(
                                onPressed: () => _showCorrectionRequestSheet(),
                                icon:
                                    const Icon(Iconsax.calendar_edit, size: 14),
                                label: const Text('Correction',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12)),
                              ),
                              const SizedBox(width: 4),
                              TextButton.icon(
                                onPressed: _showRemoteWorkRequestDialog,
                                icon: Icon(
                                    isActiveWfh || isScheduledWfh
                                        ? Iconsax.location_add
                                        : Iconsax.location,
                                    size: 14),
                                label: Text(actionLabel,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12)),
                              ),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Icon(bannerIcon, size: 18, color: bannerColor),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    bannerText,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: bannerColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton.icon(
                                onPressed: () => _showCorrectionRequestSheet(),
                                icon:
                                    const Icon(Iconsax.calendar_edit, size: 14),
                                label: const Text('Correction',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12)),
                              ),
                              const SizedBox(width: 4),
                              TextButton.icon(
                                onPressed: _showRemoteWorkRequestDialog,
                                icon: Icon(
                                    isActiveWfh || isScheduledWfh
                                        ? Iconsax.location_add
                                        : Iconsax.location,
                                    size: 14),
                                label: Text(actionLabel,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12)),
                              ),
                            ],
                          ),
                        ],
                      ),
              );
            }),
          ],

          if (_isCheckedIn || _todayActivities.isNotEmpty) ...[
            const SizedBox(height: 14),
            _buildBreakActivityCard(isMobile),
          ],

          const SizedBox(height: 24),

          // Daily Session History
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Daily Attendance Logs',
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: context.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_dailyHistory.length} Sessions Logged',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textSecondary),
                  ),
                ],
              ),
              OutlinedButton.icon(
                onPressed: () => _showCorrectionRequestSheet(),
                icon: const Icon(Iconsax.calendar_edit, size: 14),
                label: const Text('Request Correction',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  side: const BorderSide(color: AppColors.primary, width: 1.2),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          if (_dailyHistory.isEmpty)
            Container(
              padding: const EdgeInsets.all(32),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: context.border),
              ),
              child: const Text('No attendance records logged for this period.',
                  style: TextStyle(color: AppColors.textSecondary)),
            )
          else
            ..._dailyHistory.map((log) => _AttendanceLogTile(
                log: log,
                fetchedAt: _historyFetchedAt,
                onTap: () => _showLogDetails(log))),

          // My Late Arrival Requests
          if (_myLateArrivalRequests.isNotEmpty) ...[
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'My Late Arrival Requests',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                      color: context.textPrimary),
                ),
                TextButton.icon(
                  onPressed: () => _showLateArrivalRequestSheet(),
                  icon: const Icon(Iconsax.add,
                      size: 14, color: Color(0xFF8B5CF6)),
                  label: const Text('New Request',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF8B5CF6))),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ..._myLateArrivalRequests.map((req) => LateArrivalRequestTile(
                req: req, isAdmin: false, onAction: null)),
          ] else ...[
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF8B5CF6).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Iconsax.timer_pause,
                        size: 18, color: Color(0xFF8B5CF6)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Running late or arriving after shift start?',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary),
                        ),
                        const Text(
                          'Notify Admin in advance or excuse a recent late arrival (up to 3 days back)',
                          style: TextStyle(
                              fontSize: 11, color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => _showLateArrivalRequestSheet(),
                    child: const Text('Request',
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                            color: Color(0xFF8B5CF6))),
                  ),
                ],
              ),
            ),
          ],

          // My Overtime Requests (shown when approval gate is active or employee has OT request history)
          if (_overtimeEnabled &&
              (_requireOvertimeApproval || _myOvertimeRequests.isNotEmpty)) ...[
            if (_myOvertimeRequests.isNotEmpty) ...[
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'My Overtime Requests',
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: context.textPrimary),
                  ),
                  if (_requireOvertimeApproval)
                    TextButton.icon(
                      onPressed: () => _showOvertimeRequestSheet(),
                      icon: const Icon(Iconsax.add,
                          size: 14, color: Color(0xFFF59E0B)),
                      label: const Text('Request OT',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFFF59E0B))),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              ..._myOvertimeRequests.map((req) => OvertimeRequestTile(
                  req: req, isAdmin: false, onAction: null)),
            ] else ...[
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: context.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: context.border),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Iconsax.clock,
                          size: 18, color: Color(0xFFF59E0B)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Working extra hours past your shift?',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: context.textPrimary),
                          ),
                          const Text(
                            'Request Overtime approval — approved OT shows in your logs & monthly CSV',
                            style: TextStyle(
                                fontSize: 11, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => _showOvertimeRequestSheet(),
                      child: const Text('Request',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                              color: Color(0xFFF59E0B))),
                    ),
                  ],
                ),
              ),
            ],
          ],

          // My Correction Requests
          if (_myCorrectionRequests.isNotEmpty) ...[
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'My Correction Requests',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                      color: context.textPrimary),
                ),
                TextButton.icon(
                  onPressed: () => _showCorrectionRequestSheet(),
                  icon: const Icon(Iconsax.add, size: 14),
                  label: const Text('New Request',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ..._myCorrectionRequests.map((req) => CorrectionRequestTile(
                req: req, isAdmin: false, onAction: null)),
          ] else ...[
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Iconsax.calendar_edit,
                        size: 18, color: AppColors.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Missed clock-in or have wrong logs?',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary),
                        ),
                        const Text(
                          'Submit an attendance correction request to your admin',
                          style: TextStyle(
                              fontSize: 11, color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => _showCorrectionRequestSheet(),
                    child: const Text('Request',
                        style: TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 12)),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
  }

  Widget _buildBreakActivityCard(bool isMobile) {
    final active = _activeActivity;
    final isBreakActive = active != null && active['is_break'] == true;
    final activeColor = active == null
        ? AppColors.primary
        : (isBreakActive ? const Color(0xFFD97706) : const Color(0xFF2563EB));
    final activeLabel = active?['category_label']?.toString() ?? 'Break';
    final activeNote = active?['note']?.toString() ?? '';
    final activeElapsedSecs =
        ((active?['elapsed_seconds'] ?? 0) as num).toInt();

    const categories = [
      (id: 'lunch', label: 'Lunch', isBreak: true, icon: Iconsax.cup),
      (id: 'tea', label: 'Tea / Coffee', isBreak: true, icon: Iconsax.coffee),
      (id: 'personal', label: 'Personal', isBreak: true, icon: Iconsax.user),
      (id: 'other', label: 'Other', isBreak: true, icon: Iconsax.more_circle),
      (id: 'meeting', label: 'Meeting', isBreak: false, icon: Iconsax.people),
      (
        id: 'field_visit',
        label: 'Field Visit',
        isBreak: false,
        icon: Iconsax.routing
      ),
    ];

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(isMobile ? 14 : 18),
      decoration: BoxDecoration(
        color: active != null
            ? activeColor.withValues(alpha: 0.08)
            : context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: active != null
              ? activeColor.withValues(alpha: 0.45)
              : context.border,
          width: active != null ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: activeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  active != null
                      ? (isBreakActive ? Iconsax.coffee : Iconsax.people)
                      : Iconsax.timer_pause,
                  size: 18,
                  color: activeColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      active != null
                          ? (isBreakActive
                              ? 'Currently on $activeLabel Break'
                              : 'Currently in $activeLabel')
                          : 'Breaks & Work Activity',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color:
                            active != null ? activeColor : context.textPrimary,
                      ),
                    ),
                    Text(
                      active != null
                          ? (activeNote.isNotEmpty
                              ? activeNote
                              : (isBreakActive
                                  ? 'Break time is tracked separately from shift attendance'
                                  : 'Productive work activity (not deducted from Net Active Hours)'))
                          : 'Log lunch, tea, personal breaks, or meetings independently of attendance',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (_todayBreakMinutes > 0 || _isHighBreakToday)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: (_isHighBreakToday
                            ? AppColors.error
                            : const Color(0xFFD97706))
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _isHighBreakToday
                        ? 'High Break • ${_formatDurationMins(_todayBreakMinutes)}'
                        : 'Break: ${_formatDurationMins(_todayBreakMinutes)}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: _isHighBreakToday
                          ? AppColors.error
                          : const Color(0xFFD97706),
                    ),
                  ),
                ),
            ],
          ),
          if (active != null) ...[
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    const Text(
                      'Elapsed: ',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    LiveAttendanceTimer(
                      initialSeconds: activeElapsedSecs,
                      anchorTime: _statusFetchedAt,
                    ),
                  ],
                ),
                ElevatedButton.icon(
                  onPressed: _activityActionLoading ? null : _endWorkActivity,
                  icon: _activityActionLoading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Iconsax.play, size: 15, color: Colors.white),
                  label: const Text(
                    'Resume Work',
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                        color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: activeColor,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 10),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
          ] else if (_isCheckedIn) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: categories.map((cat) {
                final selected = _selectedActivityCategory == cat.id;
                final chipColor = cat.isBreak
                    ? const Color(0xFFD97706)
                    : const Color(0xFF2563EB);
                return ChoiceChip(
                  avatar: Icon(
                    cat.icon,
                    size: 14,
                    color: selected ? Colors.white : chipColor,
                  ),
                  label: Text(
                    cat.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: selected ? Colors.white : context.textPrimary,
                    ),
                  ),
                  selected: selected,
                  selectedColor: chipColor,
                  backgroundColor: context.card,
                  side: BorderSide(
                    color: selected
                        ? chipColor
                        : chipColor.withValues(alpha: 0.3),
                  ),
                  onSelected: (_) =>
                      setState(() => _selectedActivityCategory = cat.id),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _activityNoteCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: _selectedActivityCategory == 'other'
                          ? 'Reason (required for Other)...'
                          : 'Optional note (e.g. client call, quick tea)...',
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ElevatedButton.icon(
                  onPressed: _activityActionLoading ? null : _startWorkActivity,
                  icon: _activityActionLoading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Iconsax.timer_pause,
                          size: 15, color: Colors.white),
                  label: const Text(
                    'Start',
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                        color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 11),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
          ],
          if (_todayActivities.isNotEmpty) ...[
            const SizedBox(height: 12),
            Divider(color: context.border, height: 1),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ..._todayActivities.map((raw) {
                  final a = raw as Map;
                  final isBrk = a['is_break'] == true;
                  final isAct = a['is_active'] == true;
                  final lbl = a['category_label']?.toString() ?? 'Break';
                  final mins = ((a['duration_minutes'] ?? 0) as num).toInt();
                  final c = isBrk
                      ? const Color(0xFFD97706)
                      : const Color(0xFF2563EB);
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: c.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.withValues(alpha: 0.25)),
                    ),
                    child: Text(
                      isAct
                          ? '$lbl • Active'
                          : '$lbl • ${_formatDurationMins(mins)}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: c,
                      ),
                    ),
                  );
                }),
                if (_todayWorkActivityMinutes > 0)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: context.card,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Work Activity: ${_formatDurationMins(_todayWorkActivityMinutes)}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                if (_maxDailyBreakMinutes > 0 && _todayBreakMinutes > 0)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: context.card,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Daily Limit: ${_formatDurationMins(_maxDailyBreakMinutes)}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  void _showLogDetails(Map log) {
    final isAdmin = ref.read(currentUserProvider)?.canManage ?? false;
    String formatTime(String? t) {
      if (t == null || t.isEmpty) return '-';
      return t.split('.')[0];
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 600),
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(24),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Attendance Log: ${_formatDate(log['date']?.toString())}',
                      style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 16.5,
                          color: context.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Iconsax.close_circle, size: 20)),
                ],
              ),
              const SizedBox(height: 12),
              Divider(color: context.border),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Check-In: ${formatTime(log['check_in_time']?.toString())}',
                      style: const TextStyle(
                          color: AppColors.success,
                          fontWeight: FontWeight.w800,
                          fontSize: 12),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Check-Out: ${formatTime(log['check_out_time']?.toString())}',
                      style: const TextStyle(
                          color: AppColors.error,
                          fontWeight: FontWeight.w800,
                          fontSize: 12),
                    ),
                  ),
                  if (log['is_late_approved'] == true)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF8B5CF6).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: const Color(0xFF8B5CF6)
                                .withValues(alpha: 0.45)),
                      ),
                      child: const Text(
                        'Late Approved',
                        style: TextStyle(
                          color: Color(0xFF8B5CF6),
                          fontWeight: FontWeight.w800,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  if (log['is_overtime'] == true)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFD97706).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: const Color(0xFFD97706)
                                .withValues(alpha: 0.45)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Iconsax.timer_1,
                              size: 13, color: Color(0xFFD97706)),
                          const SizedBox(width: 5),
                          Text(
                            'Overtime ${(log['overtime_label'] ?? '').toString().isNotEmpty ? log['overtime_label'] : '+${log['overtime_minutes'] ?? 0}m OT'}',
                            style: const TextStyle(
                              color: Color(0xFFD97706),
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (log['is_auto_checked_out'] == true)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Iconsax.autobrightness,
                              size: 13, color: AppColors.primary),
                          SizedBox(width: 5),
                          Text(
                            'Auto Checked Out',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              if (log['activities'] != null &&
                  (log['activities'] as List).isNotEmpty) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Breaks & Work Activities',
                        style: TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 13.5)),
                    Text(
                      'Break: ${_formatDurationMins(((log['break_minutes'] ?? 0) as num).toInt())} • Net: ${((log['net_hours'] ?? log['total_hours'] ?? 0) as num).toDouble().toStringAsFixed(1)}h',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: log['is_high_break'] == true
                            ? AppColors.error
                            : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...(log['activities'] as List).map((raw) {
                  final act = raw as Map;
                  final isBrk = act['is_break'] == true;
                  final lbl = act['category_label']?.toString() ?? 'Break';
                  final note = act['note']?.toString() ?? '';
                  final mins = ((act['duration_minutes'] ?? 0) as num).toInt();
                  final isAct = act['is_active'] == true;
                  final c = isBrk
                      ? const Color(0xFFD97706)
                      : const Color(0xFF2563EB);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: c.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.withValues(alpha: 0.2)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '$lbl (${isBrk ? 'Break' : 'Work Activity'})',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12,
                                  color: c,
                                ),
                              ),
                              if (note.isNotEmpty)
                                Text(
                                  note,
                                  style: const TextStyle(
                                      fontSize: 11.5,
                                      color: AppColors.textSecondary),
                                ),
                            ],
                          ),
                        ),
                        Text(
                          '${formatTime(act['start_time']?.toString())} → ${isAct ? 'Active' : formatTime(act['end_time']?.toString())} (${_formatDurationMins(mins)})',
                          style: const TextStyle(
                              fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  );
                }),
                const SizedBox(height: 18),
              ],
              if (log['history'] != null &&
                  (log['history'] as List).isNotEmpty) ...[
                const Text('Multi-Session Timeline',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                const SizedBox(height: 8),
                ...List.generate((log['history'] as List).length, (i) {
                  final h = log['history'][i];
                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                        color: context.card,
                        borderRadius: BorderRadius.circular(10)),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Session #${i + 1}',
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 12.5)),
                        Text(
                            'In: ${formatTime(h['in']?.toString())}  →  Out: ${formatTime(h['out']?.toString())}',
                            style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  );
                }),
                const SizedBox(height: 18),
              ],
              const Text('Selfie Verification Photos',
                  style:
                      TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: log['check_in_photo'] != null
                          ? Image.network(log['check_in_photo'],
                              height: 160, fit: BoxFit.cover)
                          : Container(
                              height: 120,
                              color: context.card,
                              alignment: Alignment.center,
                              child: const Text('No Check-In Photo',
                                  style: TextStyle(fontSize: 11))),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: log['check_out_photo'] != null
                          ? Image.network(log['check_out_photo'],
                              height: 160, fit: BoxFit.cover)
                          : Container(
                              height: 120,
                              color: context.card,
                              alignment: Alignment.center,
                              child: const Text('No Check-Out Photo',
                                  style: TextStyle(fontSize: 11))),
                    ),
                  ),
                ],
              ),
              if (!isAdmin) ...[
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    final rawDate = log['date']?.toString();
                    String? dateStr;
                    if (rawDate != null) {
                      try {
                        if (rawDate.contains('T')) {
                          final nd = DateTime.parse(rawDate).toNepaliDateTime();
                          dateStr =
                              '${nd.year}-${nd.month.toString().padLeft(2, '0')}-${nd.day.toString().padLeft(2, '0')}';
                        } else {
                          final nd = NepaliDateTime.parse(rawDate);
                          dateStr =
                              '${nd.year}-${nd.month.toString().padLeft(2, '0')}-${nd.day.toString().padLeft(2, '0')}';
                        }
                      } catch (_) {
                        dateStr = rawDate.split('T')[0];
                      }
                    }
                    _showCorrectionRequestSheet(
                      initialDate: dateStr,
                      initialCheckIn:
                          formatTime(log['check_in_time']?.toString()),
                      initialCheckOut:
                          formatTime(log['check_out_time']?.toString()),
                    );
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(double.infinity, 44),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Iconsax.calendar_edit, size: 16),
                  label: const Text('Request Correction for this Date',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                const SizedBox(height: 8),
              ] else
                const SizedBox(height: 20),
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 44),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Close Log Details'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmployeeGrid() {
    if (_employeesLoading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(40),
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      );
    }

    final filtered = _employees.where((e) {
      final name =
          ('${e['user']?['first_name'] ?? ''} ${e['user']?['last_name'] ?? ''}')
              .toLowerCase();
      return name.contains(_employeeSearch.toLowerCase());
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Search Bar
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: TextField(
            onChanged: (v) => setState(() => _employeeSearch = v),
            decoration: InputDecoration(
              hintText: 'Search staff members by name…',
              prefixIcon: const Icon(Iconsax.search_normal, size: 20),
              suffixIcon: _employeeSearch.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Iconsax.close_circle, size: 18),
                      onPressed: () => setState(() => _employeeSearch = ''),
                    )
                  : null,
            ),
          ),
        ),
        if (filtered.isEmpty)
          Container(
            padding: const EdgeInsets.all(32),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.border),
            ),
            child: const Text('No matching employees found.',
                style: TextStyle(color: AppColors.textSecondary)),
          )
        else
          ResponsiveGridList(
            minItemWidth: 260,
            spacing: 14,
            runSpacing: 14,
            scrollable: false,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: filtered.length,
            itemBuilder: (_, i) {
              final emp = filtered[i];
              final user = emp['user'] as Map? ?? {};
              final firstName = user['first_name'] ?? '';
              final lastName = user['last_name'] ?? '';
              final fullName = '$firstName $lastName'.trim().isEmpty
                  ? 'Employee'
                  : '$firstName $lastName'.trim();
              final avatar = user['profile_picture'] as String?;
              final empType =
                  (emp['employee_type'] as String? ?? '').replaceAll('_', ' ');
              final empId = emp['id'] as int;
              final livePres = _adminTodayPresence[empId];
              final liveAct = livePres?['active_activity'] is Map
                  ? livePres!['active_activity'] as Map
                  : null;
              final todayBrk =
                  ((livePres?['today_break_minutes'] ?? 0) as num).toInt();
              final isHighBrk = livePres?['is_high_break_today'] == true;

              return _EmployeeAttendanceCard(
                name: fullName,
                employeeType: empType,
                avatarUrl: avatar,
                activeActivityLabel: liveAct?['category_label']?.toString(),
                activeActivityIsBreak: liveAct?['is_break'] == true,
                activeActivityMinutes:
                    ((liveAct?['duration_minutes'] ?? 0) as num).toInt(),
                todayBreakMinutes: todayBrk,
                isHighBreakToday: isHighBrk,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => EmployeeAttendanceLogsScreen(
                      employeeId: empId,
                      employeeName: fullName,
                      avatarUrl: avatar,
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildRemoteAccessTab() {
    if (_remoteLoading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(40),
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_pendingRemoteRequests.isNotEmpty) ...[
          Text('Pending Remote Requests',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: context.textPrimary)),
          const SizedBox(height: 12),
          ..._pendingRemoteRequests.map((req) {
            final lat = req['latitude'];
            final lng = req['longitude'];
            final reqFrom = req['from_date']?.toString();
            final reqTo = req['to_date']?.toString();
            final dateRangeText = _formatBsRange(reqFrom, reqTo);
            return Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                    width: 1.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(req['employee_name'] ?? 'Employee',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                              color: context.textPrimary)),
                      Text(
                          'Requested: ${_formatRemoteDate(req['created_at']?.toString())}',
                          style: const TextStyle(
                              fontSize: 11.5, color: AppColors.textSecondary)),
                    ],
                  ),
                  if (dateRangeText.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: AppColors.accent.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Iconsax.calendar_1,
                              size: 13, color: AppColors.accent),
                          const SizedBox(width: 6),
                          Text(
                            'WFH Dates: $dateRangeText',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text('Reason: "${req['reason']}"',
                      style: const TextStyle(
                          fontSize: 13, fontStyle: FontStyle.italic)),
                  const SizedBox(height: 10),
                  // Coordinate badge + Map button
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.2)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Iconsax.location,
                            size: 15, color: AppColors.primary),
                        const SizedBox(width: 6),
                        Text(
                          'GPS: ${lat ?? 'N/A'}, ${lng ?? 'N/A'}',
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primary),
                        ),
                        if (lat != null && lng != null) ...[
                          const SizedBox(width: 10),
                          InkWell(
                            onTap: () async {
                              final uri = Uri.parse(
                                  'https://www.google.com/maps/search/?api=1&query=$lat,$lng');
                              if (await canLaunchUrl(uri)) {
                                await launchUrl(uri,
                                    mode: LaunchMode.externalApplication);
                              }
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal: 4, vertical: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Iconsax.map,
                                      size: 14, color: AppColors.primary),
                                  SizedBox(width: 4),
                                  Text(
                                    'View Map',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.primary,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () =>
                              _actionRemoteRequest(req['id'], 'rejected'),
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEF4444)
                                  .withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: const Color(0xFFEF4444), width: 1.5),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Iconsax.close_circle,
                                    size: 16, color: Color(0xFFEF4444)),
                                SizedBox(width: 6),
                                Text(
                                  'Reject',
                                  style: TextStyle(
                                    color: Color(0xFFEF4444),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () =>
                              _actionRemoteRequest(req['id'], 'approved'),
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 20, vertical: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981),
                              borderRadius: BorderRadius.circular(12),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFF10B981)
                                      .withValues(alpha: 0.35),
                                  blurRadius: 10,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Iconsax.tick_circle,
                                    size: 16, color: Colors.white),
                                SizedBox(width: 6),
                                Text(
                                  'Approve WFH',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 20),
        ],
        Text('All Staff Remote Geofence Status',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: context.textPrimary)),
        const SizedBox(height: 12),
        if (_remoteEmployees.isEmpty)
          const Text('No employees found.',
              style: TextStyle(color: AppColors.textSecondary))
        else
          ..._remoteEmployees.map((e) {
            final rStatus = (e['remote_status'] ??
                    (e['has_remote_permission'] == true
                        ? 'active'
                        : 'inactive'))
                .toString();
            final isActive = rStatus == 'active';
            final isScheduled = rStatus == 'scheduled';
            final hasRemoteWindow = isActive || isScheduled;
            final employeeId = e['employee_id'] as int;
            final rLat = (e['remote_lat'] as num?)?.toDouble();
            final rLng = (e['remote_lng'] as num?)?.toDouble();
            final eFrom = e['from_date']?.toString();
            final eTo = e['to_date']?.toString();
            final rangeText = _formatBsRange(eFrom, eTo);
            final statusColor = isActive
                ? AppColors.success
                : (isScheduled ? AppColors.primary : AppColors.textSecondary);

            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isActive
                          ? Iconsax.location_tick
                          : (isScheduled
                              ? Iconsax.calendar_tick
                              : Iconsax.location_cross),
                      color: statusColor,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e['employee_name'] ?? 'Staff Member',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              color: context.textPrimary),
                        ),
                        const SizedBox(height: 4),
                        if (hasRemoteWindow) ...[
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: statusColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: statusColor.withValues(alpha: 0.3)),
                                ),
                                child: Text(
                                  isActive
                                      ? (rangeText.isNotEmpty
                                          ? 'WFH Active • $rangeText'
                                          : 'WFH Active • Permanent')
                                      : 'Scheduled • $rangeText',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: statusColor,
                                  ),
                                ),
                              ),
                              if (rLat != null && rLat != 0.0)
                                Text(
                                  'GPS: ${rLat.toStringAsFixed(4)}, ${rLng?.toStringAsFixed(4)} (50m)',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                            ],
                          ),
                        ] else ...[
                          Text(
                            'Standard in-office geofence (${_officeRadiusCtrl.text.trim().isEmpty ? '100' : _officeRadiusCtrl.text.trim()}m radius)',
                            style: const TextStyle(
                                fontSize: 11.5, color: AppColors.textSecondary),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasRemoteWindow &&
                      rLat != null &&
                      rLng != null &&
                      rLat != 0.0) ...[
                    IconButton(
                      icon: const Icon(Iconsax.map,
                          color: AppColors.primary, size: 20),
                      tooltip: 'View location on Google Maps',
                      onPressed: () async {
                        final uri = Uri.parse(
                            'https://www.google.com/maps/search/?api=1&query=$rLat,$rLng');
                        if (await canLaunchUrl(uri)) {
                          await launchUrl(uri,
                              mode: LaunchMode.externalApplication);
                        }
                      },
                    ),
                  ],
                  if (hasRemoteWindow) ...[
                    IconButton(
                      icon: const Icon(Iconsax.edit,
                          color: AppColors.primary, size: 19),
                      tooltip: 'Edit remote coordinates & dates',
                      onPressed: () => _showSetRemoteLocationDialog(
                        employeeId,
                        e['employee_name'] ?? 'Staff Member',
                        initialLat: rLat,
                        initialLng: rLng,
                        initialFromDate: eFrom,
                        initialToDate: eTo,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Iconsax.close_circle,
                          color: AppColors.error, size: 20),
                      tooltip: 'Revoke remote permission',
                      onPressed: () => _removeRemoteLocation(employeeId),
                    ),
                  ] else ...[
                    IconButton(
                      icon: const Icon(Iconsax.location_add,
                          color: AppColors.primary, size: 20),
                      tooltip: 'Grant & enter remote GPS coordinates',
                      onPressed: () => _showSetRemoteLocationDialog(
                        employeeId,
                        e['employee_name'] ?? 'Staff Member',
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _buildAdminCorrectionTab() {
    final filters = [
      {'id': 'pending', 'label': 'Pending', 'count': _pendingCorrectionRequests.length},
      {'id': 'approved', 'label': 'Approved History'},
      {'id': 'rejected', 'label': 'Rejected History'},
      {'id': 'all', 'label': 'All Records'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters.map((f) {
              final id = f['id'] as String;
              final isSelected = _adminCorrectionStatus == id;
              final count = f['count'] as int?;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: Text(
                    count != null ? '${f['label']} ($count)' : '${f['label']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                      color: isSelected ? Colors.white : context.textPrimary,
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: AppColors.primary,
                  backgroundColor: context.surface,
                  checkmarkColor: Colors.white,
                  showCheckmark: false,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: isSelected ? AppColors.primary : context.border,
                    ),
                  ),
                  onSelected: (val) {
                    if (val) {
                      _loadPendingCorrections(status: id);
                    }
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 16),
        if (_correctionLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(40),
              child: CircularProgressIndicator(color: AppColors.primary),
            ),
          )
        else if (_adminCorrectionRequests.isEmpty)
          Container(
            padding: const EdgeInsets.all(32),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.border),
            ),
            child: Text(
              _adminCorrectionStatus == 'approved'
                  ? 'No approved attendance corrections found.'
                  : (_adminCorrectionStatus == 'rejected'
                      ? 'No rejected attendance corrections found.'
                      : (_adminCorrectionStatus == 'pending'
                          ? 'No pending attendance correction requests.'
                          : 'No attendance correction records found.')),
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          )
        else
          ..._adminCorrectionRequests.map(
            (req) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: CorrectionRequestTile(
                req: req,
                isAdmin: true,
                onAction: (action, note) =>
                    _actionCorrectionRequest(req['id'] as int, action, note),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildAdminOvertimeTab() {
    final filters = [
      {
        'id': 'pending',
        'label': 'Pending',
        'count': _pendingOvertimeRequests.length
      },
      {'id': 'approved', 'label': 'Approved History'},
      {'id': 'rejected', 'label': 'Rejected History'},
      {'id': 'all', 'label': 'All Records'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters.map((f) {
              final id = f['id'] as String;
              final isSelected = _adminOvertimeStatus == id;
              final count = f['count'] as int?;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: Text(
                    count != null ? '${f['label']} ($count)' : '${f['label']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          isSelected ? FontWeight.w800 : FontWeight.w600,
                      color: isSelected ? Colors.white : context.textPrimary,
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: const Color(0xFFF59E0B),
                  backgroundColor: context.surface,
                  checkmarkColor: Colors.white,
                  showCheckmark: false,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: isSelected
                          ? const Color(0xFFF59E0B)
                          : context.border,
                    ),
                  ),
                  onSelected: (val) {
                    if (val) {
                      _loadOvertimeRequests(status: id);
                    }
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 16),
        if (_overtimeLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(40),
              child: CircularProgressIndicator(color: Color(0xFFF59E0B)),
            ),
          )
        else if (_adminOvertimeRequests.isEmpty)
          Container(
            padding: const EdgeInsets.all(32),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.border),
            ),
            child: Text(
              _adminOvertimeStatus == 'approved'
                  ? 'No approved overtime requests found.'
                  : (_adminOvertimeStatus == 'rejected'
                      ? 'No rejected overtime requests found.'
                      : (_adminOvertimeStatus == 'pending'
                          ? 'No pending overtime requests.'
                          : 'No overtime request records found.')),
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          )
        else
          ..._adminOvertimeRequests.map(
            (req) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: OvertimeRequestTile(
                req: req,
                isAdmin: true,
                onAction: (action, approvedMins, note) =>
                    _actionOvertimeRequest(
                        req['id'] as int, action, approvedMins, note),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildAdminLateArrivalTab() {
    final filters = [
      {
        'id': 'pending',
        'label': 'Pending',
        'count': _pendingLateArrivalRequests.length
      },
      {'id': 'approved', 'label': 'Approved History'},
      {'id': 'rejected', 'label': 'Rejected History'},
      {'id': 'all', 'label': 'All Records'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters.map((f) {
              final id = f['id'] as String;
              final isSelected = _adminLateArrivalStatus == id;
              final count = f['count'] as int?;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: Text(
                    count != null ? '${f['label']} ($count)' : '${f['label']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          isSelected ? FontWeight.w800 : FontWeight.w600,
                      color: isSelected ? Colors.white : context.textPrimary,
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: const Color(0xFF8B5CF6),
                  backgroundColor: context.surface,
                  checkmarkColor: Colors.white,
                  showCheckmark: false,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: isSelected
                          ? const Color(0xFF8B5CF6)
                          : context.border,
                    ),
                  ),
                  onSelected: (val) {
                    if (val) {
                      _loadLateArrivalRequests(status: id);
                    }
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 16),
        if (_lateArrivalLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(40),
              child: CircularProgressIndicator(color: Color(0xFF8B5CF6)),
            ),
          )
        else if (_adminLateArrivalRequests.isEmpty)
          Container(
            padding: const EdgeInsets.all(32),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.border),
            ),
            child: Text(
              _adminLateArrivalStatus == 'approved'
                  ? 'No approved late arrival requests found.'
                  : (_adminLateArrivalStatus == 'rejected'
                      ? 'No rejected late arrival requests found.'
                      : (_adminLateArrivalStatus == 'pending'
                          ? 'No pending late arrival requests.'
                          : 'No late arrival request records found.')),
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          )
        else
          ..._adminLateArrivalRequests.map(
            (req) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: LateArrivalRequestTile(
                req: req,
                isAdmin: true,
                onAction: (action, note) =>
                    _actionLateArrivalRequest(req['id'] as int, action, note),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGeofenceSettingsTab(bool isMobile) {
    if (_geofenceLoading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(40),
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      );
    }

    final isDark = context.isDark;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Office Coordinates & Geofencing Card
          Container(
            padding: EdgeInsets.all(isMobile ? 16 : 24),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: context.border, width: 1),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.03),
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
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Iconsax.location,
                              color: AppColors.primary, size: 22),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Office Coordinates & Geofencing',
                              style: TextStyle(
                                fontSize: isMobile ? 15 : 17,
                                fontWeight: FontWeight.w800,
                                color: context.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            const Text(
                              'Define the physical GPS boundary for on-site staff clock-ins',
                              style: TextStyle(
                                  fontSize: 12, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (!isMobile)
                      OutlinedButton.icon(
                        onPressed: _detectingOfficeLocation
                            ? null
                            : _detectOfficeLocation,
                        icon: _detectingOfficeLocation
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: AppColors.primary))
                            : const Icon(Iconsax.gps,
                                size: 16, color: AppColors.primary),
                        label: const Text('Detect Current GPS',
                            style: TextStyle(
                                fontSize: 12.5, fontWeight: FontWeight.w700)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.primary,
                          side: const BorderSide(color: AppColors.primary),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                        ),
                      ),
                  ],
                ),
                if (isMobile) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _detectingOfficeLocation
                          ? null
                          : _detectOfficeLocation,
                      icon: _detectingOfficeLocation
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: AppColors.primary))
                          : const Icon(Iconsax.gps,
                              size: 16, color: AppColors.primary),
                      label: const Text('Detect Current GPS Location',
                          style: TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w700)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.primary,
                        side: const BorderSide(color: AppColors.primary),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Divider(color: context.border, height: 1),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _officeLatCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true, signed: true),
                        decoration: const InputDecoration(
                          labelText: 'Office Latitude *',
                          hintText: 'e.g. 27.717245',
                          prefixIcon: Icon(Iconsax.map, size: 18),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: TextField(
                        controller: _officeLngCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true, signed: true),
                        decoration: const InputDecoration(
                          labelText: 'Office Longitude *',
                          hintText: 'e.g. 85.324056',
                          prefixIcon: Icon(Iconsax.map_1, size: 18),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _officeRadiusCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Allowed Check-In Radius (Meters) *',
                    hintText: 'e.g. 100',
                    prefixIcon: Icon(Iconsax.radar, size: 18),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [50, 100, 200, 500].map((r) {
                    final isSel = _officeRadiusCtrl.text == r.toString();
                    return ActionChip(
                      label: Text('${r}m',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  isSel ? FontWeight.w800 : FontWeight.w600,
                              color:
                                  isSel ? Colors.white : context.textPrimary)),
                      backgroundColor: isSel ? AppColors.primary : context.card,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                              color:
                                  isSel ? AppColors.primary : context.border)),
                      onPressed: () =>
                          setState(() => _officeRadiusCtrl.text = r.toString()),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),

          // Shift Schedule, Check-Out Mode & Overtime Card
          Container(
            padding: EdgeInsets.all(isMobile ? 16 : 24),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: context.border, width: 1),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.03),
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
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Iconsax.clock,
                          color: AppColors.primary, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Shift Schedule, Check-Out Mode & Overtime',
                            style: TextStyle(
                              fontSize: isMobile ? 15 : 17,
                              fontWeight: FontWeight.w800,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            'Control allowed check-in hours, auto vs. manual check-out, and overtime flagging',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Divider(color: context.border, height: 1),
                const SizedBox(height: 16),

                // Attendance Mode Selector (Manual vs Auto)
                Text(
                  'Attendance Mode (Auto vs. Manual)',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: context.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, c) {
                    final narrow = c.maxWidth < 460;
                    Widget modeOption({
                      required String value,
                      required String title,
                      required String subtitle,
                      required IconData icon,
                      required Color color,
                    }) {
                      final selected = _settingsCheckoutMode == value;
                      return InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () =>
                            setState(() => _settingsCheckoutMode = value),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: selected
                                ? color.withValues(alpha: 0.1)
                                : context.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: selected ? color : context.border,
                              width: selected ? 1.8 : 1,
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(icon, size: 18, color: color),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            title,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w800,
                                              color: selected
                                                  ? color
                                                  : context.textPrimary,
                                            ),
                                          ),
                                        ),
                                        Icon(
                                          selected
                                              ? Iconsax.tick_circle5
                                              : Iconsax.record,
                                          size: 18,
                                          color: selected
                                              ? color
                                              : AppColors.textSecondary,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      subtitle,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    final manualCard = modeOption(
                      value: 'manual',
                      title: 'Manual Mode',
                      subtitle:
                          'Manual Check-In & Check-Out. Check-outs past grace clearly show Overtime.',
                      icon: Iconsax.timer_1,
                      color: const Color(0xFFF59E0B),
                    );
                    final autoCard = modeOption(
                      value: 'auto',
                      title: 'Auto Mode (Auto In & Out)',
                      subtitle:
                          'Auto Check-In (shift hours) & Auto Check-Out (at/after Check-Out Time) when opening Attendance inside geofence. Tracks Overtime.',
                      icon: Iconsax.autobrightness,
                      color: AppColors.primary,
                    );

                    if (narrow) {
                      return Column(
                        children: [
                          manualCard,
                          const SizedBox(height: 10),
                          autoCard,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: manualCard),
                        const SizedBox(width: 12),
                        Expanded(child: autoCard),
                      ],
                    );
                  },
                ),

                const SizedBox(height: 16),

                // Check-In Time & Check-Out Time Pickers
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () async {
                          final picked = await showTimePicker(
                            context: context,
                            initialTime: _settingsCheckInTime ??
                                const TimeOfDay(hour: 9, minute: 30),
                          );
                          if (picked != null && mounted) {
                            setState(() => _settingsCheckInTime = picked);
                          }
                        },
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'Check-In Time',
                            prefixIcon: const Icon(Iconsax.login, size: 18),
                            suffixIcon: _settingsCheckInTime != null
                                ? IconButton(
                                    icon: const Icon(Iconsax.close_circle,
                                        size: 16),
                                    tooltip: 'Clear',
                                    onPressed: () => setState(
                                        () => _settingsCheckInTime = null),
                                  )
                                : null,
                          ),
                          child: Text(
                            _formatTimeOfDay12h(_settingsCheckInTime),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              color: _settingsCheckInTime != null
                                  ? context.textPrimary
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () async {
                          final picked = await showTimePicker(
                            context: context,
                            initialTime: _settingsCheckOutTime ??
                                const TimeOfDay(hour: 17, minute: 0),
                          );
                          if (picked != null && mounted) {
                            setState(() => _settingsCheckOutTime = picked);
                          }
                        },
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'Check-Out Time',
                            prefixIcon: const Icon(Iconsax.logout, size: 18),
                            suffixIcon: _settingsCheckOutTime != null
                                ? IconButton(
                                    icon: const Icon(Iconsax.close_circle,
                                        size: 16),
                                    tooltip: 'Clear',
                                    onPressed: () => setState(
                                        () => _settingsCheckOutTime = null),
                                  )
                                : null,
                          ),
                          child: Text(
                            _formatTimeOfDay12h(_settingsCheckOutTime),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              color: _settingsCheckOutTime != null
                                  ? context.textPrimary
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 12),
                Material(
                  type: MaterialType.transparency,
                  child: SwitchListTile(
                    title: const Text(
                      'Restrict Check-In to Shift Window',
                      style:
                          TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                    subtitle: Text(
                      _settingsCheckInTime != null &&
                              _settingsCheckOutTime != null
                          ? 'Employees (In-Office & WFH) can only check in between ${_formatTimeOfDay12h(_settingsCheckInTime)} and ${_formatTimeOfDay12h(_settingsCheckOutTime)}.'
                          : 'When enabled, staff can only check in between the configured Check-In and Check-Out times.',
                      style: const TextStyle(fontSize: 12),
                    ),
                    value: _settingsEnforceCheckInWindow,
                    onChanged: (v) =>
                        setState(() => _settingsEnforceCheckInWindow = v),
                    activeThumbColor: AppColors.primary,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),

                const SizedBox(height: 14),
                Divider(color: context.border, height: 1),
                const SizedBox(height: 14),

                // Global Overtime Policy Section
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Iconsax.clock,
                        size: 18,
                        color: Color(0xFFF59E0B),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Global Overtime Policy',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              color: context.textPrimary,
                            ),
                          ),
                          const Text(
                            'Controls overtime eligibility across check-outs, auto check-outs, live badges & approved corrections.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Material(
                  type: MaterialType.transparency,
                  child: SwitchListTile(
                    title: const Text(
                      'Enable Overtime Tracking',
                      style:
                          TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                    subtitle: const Text(
                      'Turn off to record 0m Overtime organization-wide going forward.',
                      style: TextStyle(fontSize: 12),
                    ),
                    value: _settingsOvertimeEnabled,
                    onChanged: (v) =>
                        setState(() => _settingsOvertimeEnabled = v),
                    activeThumbColor: const Color(0xFFF59E0B),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),

                if (_settingsOvertimeEnabled) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Overtime Calculation Mode',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...([
                    (
                      'strict_checkin_and_shift',
                      'Strict Check-In + Full Shift (Recommended)',
                      'Must check in within Check-In Grace, complete full shift hours, and check out after Check-Out Time + OT Grace. Late arrivals earn 0m OT.',
                      Iconsax.shield_tick,
                      const Color(0xFF10B981),
                    ),
                    (
                      'full_shift_duration',
                      'Full Shift Duration (Make-Up Late Time)',
                      'Late check-in is allowed, but employees must complete full shift hours AND stay past Check-Out Time + OT Grace before earning OT.',
                      Iconsax.timer_1,
                      AppColors.primary,
                    ),
                    (
                      'after_checkout_only',
                      'After Check-Out Time Only (Legacy)',
                      'Counts any check-out past Check-Out Time + OT Grace regardless of arrival time or total shift hours worked.',
                      Iconsax.clock,
                      const Color(0xFFF59E0B),
                    ),
                  ].map((item) {
                    final value = item.$1;
                    final title = item.$2;
                    final subtitle = item.$3;
                    final icon = item.$4;
                    final color = item.$5;
                    final selected = _settingsOvertimePolicyMode == value;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(
                            () => _settingsOvertimePolicyMode = value),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: selected
                                ? color.withValues(alpha: 0.08)
                                : context.card,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected ? color : context.border,
                              width: selected ? 1.6 : 1,
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(icon, size: 18, color: color),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            title,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              color: selected
                                                  ? color
                                                  : context.textPrimary,
                                            ),
                                          ),
                                        ),
                                        Icon(
                                          selected
                                              ? Iconsax.tick_circle5
                                              : Iconsax.record,
                                          size: 17,
                                          color: selected
                                              ? color
                                              : AppColors.textSecondary,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  })),
                  const SizedBox(height: 8),
                  if (_settingsOvertimePolicyMode ==
                      'strict_checkin_and_shift') ...[
                    TextField(
                      controller: _overtimeCheckInGraceCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Check-In Grace for Overtime (Minutes)',
                        hintText: 'e.g. 10',
                        helperText:
                            'Employees arriving later than Check-In Time + this grace (e.g. > 9:40 AM for a 9:30 AM shift) are ineligible for Overtime that day.',
                        helperMaxLines: 2,
                        prefixIcon: Icon(Iconsax.login, size: 18),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: _overtimeGraceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Overtime Grace Period (Minutes)',
                      hintText: 'e.g. 10',
                      helperText:
                          'Minimum extra minutes required after Check-Out Time before Overtime triggers (once exceeded, OT counts from shift end).',
                      helperMaxLines: 2,
                      prefixIcon: Icon(Iconsax.timer_start, size: 18),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Material(
                    type: MaterialType.transparency,
                    child: SwitchListTile(
                      title: const Text(
                        'Deduct Break Time from Overtime',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                      subtitle: const Text(
                        'When enabled, logged breaks (Lunch, Tea, Personal) are subtracted from worked hours before calculating Overtime. Meetings & Field Visits are never deducted.',
                        style: TextStyle(fontSize: 11.5),
                      ),
                      value: _settingsDeductBreaksFromOvertime,
                      onChanged: (v) => setState(
                          () => _settingsDeductBreaksFromOvertime = v),
                      activeThumbColor: const Color(0xFFF59E0B),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Material(
                    type: MaterialType.transparency,
                    child: SwitchListTile(
                      title: const Text(
                        'Require Admin Approval for Overtime',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                      subtitle: const Text(
                        'When enabled, overtime stays hidden (0m) in Attendance Logs, Analytics Chart, and CSV exports until an Admin approves the employee\'s Overtime Request.',
                        style: TextStyle(fontSize: 11.5),
                      ),
                      value: _settingsRequireOvertimeApproval,
                      onChanged: (v) => setState(
                          () => _settingsRequireOvertimeApproval = v),
                      activeThumbColor: const Color(0xFFF59E0B),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ],

                if (_settingsCheckoutMode == 'auto') ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.25)),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Iconsax.info_circle,
                            size: 16, color: AppColors.primary),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'In Auto Mode, opening Attendance inside the office/WFH geofence automatically checks staff in during shift hours and checks them out at or after Check-Out Time (with a 5s Cancel button). Sessions are never closed while outside geofence, and check-outs past grace record Overtime.',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Divider(color: context.border, height: 1),
                const SizedBox(height: 14),
                TextField(
                  controller: _maxDailyBreakCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Daily Break Warning Threshold (Minutes)',
                    hintText: 'e.g. 60',
                    helperText:
                        'Shows an informational "High Break" fluctuation alert for Admin when daily breaks exceed this limit (does not affect payroll).',
                    helperMaxLines: 2,
                    prefixIcon: Icon(Iconsax.coffee, size: 18),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),

          // Attendance Policy Rules Card
          Container(
            padding: EdgeInsets.all(isMobile ? 16 : 24),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: context.border, width: 1),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.03),
                    blurRadius: 16,
                    offset: const Offset(0, 4))
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                          color:
                              const Color(0xFF10B981).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Iconsax.shield_tick,
                          color: Color(0xFF10B981), size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Attendance Enforcement Policies',
                              style: TextStyle(
                                  fontSize: isMobile ? 15 : 17,
                                  fontWeight: FontWeight.w800,
                                  color: context.textPrimary)),
                          const SizedBox(height: 2),
                          const Text(
                              'Master toggles governing how staff can clock in',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Divider(color: context.border, height: 1),
                const SizedBox(height: 8),
                Material(
                  type: MaterialType.transparency,
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: const Text(
                            'Enable In-Office Geofenced Attendance',
                            style: TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: const Text(
                            'Enforces GPS radius check when clocking in on-site at the office',
                            style: TextStyle(fontSize: 12)),
                        value: _enableInOffice,
                        onChanged: (v) => setState(() => _enableInOffice = v),
                        activeThumbColor: AppColors.primary,
                        contentPadding: EdgeInsets.zero,
                      ),
                      const Divider(),
                      SwitchListTile(
                        title: const Text('Enable Remote / WFH Attendance',
                            style: TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: const Text(
                            'Master switch allowing staff with approved remote permissions to clock in',
                            style: TextStyle(fontSize: 12)),
                        value: _enableRemote,
                        onChanged: (v) => setState(() => _enableRemote = v),
                        activeThumbColor: AppColors.primary,
                        contentPadding: EdgeInsets.zero,
                      ),
                      const Divider(),
                      SwitchListTile(
                        title: const Text('Enable Daily Performance',
                            style: TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: const Text(
                            'Controls employee performance & appraisal visibility. Administrators always retain full access.',
                            style: TextStyle(fontSize: 12)),
                        value: _enableDailyPerformance,
                        onChanged: (v) =>
                            setState(() => _enableDailyPerformance = v),
                        activeThumbColor: AppColors.primary,
                        contentPadding: EdgeInsets.zero,
                      ),
                      const Divider(height: 24),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(7),
                            decoration: BoxDecoration(
                              color: AppColors.warning.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: const Icon(Iconsax.warning_2,
                                color: AppColors.warning, size: 17),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Attendance Correction & Performance Policy',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14,
                                    color: context.textPrimary,
                                  ),
                                ),
                                const Text(
                                  'Warns employees when monthly corrections exceed the free threshold',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      LayoutBuilder(
                        builder: (context, c) {
                          final narrow = c.maxWidth < 500;
                          final maxFreeField = TextField(
                            controller: _maxFreeCorrectionsCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Monthly Free Corrections Limit',
                              hintText: 'e.g. 2',
                              prefixIcon: Icon(Iconsax.calendar_edit, size: 18),
                            ),
                          );
                          final penaltyField = TextField(
                            controller: _correctionPenaltyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: const InputDecoration(
                              labelText: 'Impact Points per Extra Correction',
                              hintText: 'e.g. 0.5',
                              prefixIcon: Icon(Iconsax.trend_down, size: 18),
                            ),
                          );
                          if (narrow) {
                            return Column(
                              children: [
                                maxFreeField,
                                const SizedBox(height: 12),
                                penaltyField,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: maxFreeField),
                              const SizedBox(width: 12),
                              Expanded(child: penaltyField),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        title: const Text(
                          'Count Rejected Corrections Toward Monthly Limit',
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 13.5),
                        ),
                        subtitle: const Text(
                          'When off, only pending and approved correction requests count toward the monthly warning threshold.',
                          style: TextStyle(fontSize: 11.5),
                        ),
                        value: _countRejectedCorrections,
                        onChanged: (v) =>
                            setState(() => _countRejectedCorrections = v),
                        activeThumbColor: AppColors.primary,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),

          // Save Button
          Container(
            width: double.infinity,
            height: 50,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: const LinearGradient(
                  colors: [AppColors.primary, AppColors.primaryDark]),
              boxShadow: [
                BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 4))
              ],
            ),
            child: ElevatedButton(
              onPressed: _geofenceSaving ? null : _saveGeofenceSettings,
              style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16))),
              child: _geofenceSaving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Iconsax.save_2, size: 18, color: Colors.white),
                        SizedBox(width: 8),
                        Text('Save Geofence & Rules',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 15)),
                      ],
                    ),
            ),
          ),

          const SizedBox(height: 40),
        ],
      ),
    );
  }
}

// ─── Employee Attendance Card ────────────────────────────────────────────────
class _EmployeeAttendanceCard extends StatelessWidget {
  final String name;
  final String employeeType;
  final String? avatarUrl;
  final String? activeActivityLabel;
  final bool activeActivityIsBreak;
  final int activeActivityMinutes;
  final int todayBreakMinutes;
  final bool isHighBreakToday;
  final VoidCallback onTap;

  const _EmployeeAttendanceCard({
    required this.name,
    required this.employeeType,
    this.avatarUrl,
    this.activeActivityLabel,
    this.activeActivityIsBreak = true,
    this.activeActivityMinutes = 0,
    this.todayBreakMinutes = 0,
    this.isHighBreakToday = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final initials = name
        .trim()
        .split(' ')
        .map((w) => w.isNotEmpty ? w[0] : '')
        .take(2)
        .join()
        .toUpperCase();

    return Container(
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.border),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircleAvatar(
                  radius: 30,
                  backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                  backgroundImage:
                      avatarUrl != null ? NetworkImage(avatarUrl!) : null,
                  child: avatarUrl == null
                      ? Text(initials,
                          style: const TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w900,
                              fontSize: 18))
                      : null,
                ),
                const SizedBox(height: 12),
                Text(
                  name,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                      color: context.textPrimary),
                ),
                const SizedBox(height: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: context.card,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: context.border),
                  ),
                  child: Text(
                    employeeType.isNotEmpty ? employeeType : 'Full Time',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary),
                  ),
                ),
                if (activeActivityLabel != null &&
                    activeActivityLabel!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (activeActivityIsBreak
                              ? const Color(0xFFD97706)
                              : const Color(0xFF2563EB))
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${activeActivityIsBreak ? 'On' : 'In'} $activeActivityLabel • ${activeActivityMinutes}m',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: activeActivityIsBreak
                            ? const Color(0xFFD97706)
                            : const Color(0xFF2563EB),
                      ),
                    ),
                  ),
                ] else if (isHighBreakToday) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'High Break • ${todayBreakMinutes}m',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.error,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                const Text('Tap to view history →',
                    style: TextStyle(
                        fontSize: 10.5, color: AppColors.textSecondary)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Attendance Log Tile ──────────────────────────────────────────────────────
class _AttendanceLogTile extends StatelessWidget {
  final Map log;
  final DateTime fetchedAt;
  final VoidCallback? onTap;
  const _AttendanceLogTile({
    required this.log,
    required this.fetchedAt,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final checkedIn = log['check_in_time'] != null;
    final checkedOut = log['check_out_time'] != null;
    final isRemote = log['is_remote'] == true;
    final isOvertime = log['is_overtime'] == true;
    final int overtimeMinutes = ((log['overtime_minutes'] ?? 0) as num).toInt();
    final String overtimeLabel = (log['overtime_label'] ?? '').toString().isNotEmpty
        ? log['overtime_label'].toString()
        : '+${overtimeMinutes}m OT';
    final isAutoCheckedOut = log['is_auto_checked_out'] == true;
    final isLateApproved = log['is_late_approved'] == true;
    final int breakMinutes = ((log['break_minutes'] ?? 0) as num).toInt();
    final bool isHighBreak = log['is_high_break'] == true;
    final double netHours =
        ((log['net_hours'] ?? log['total_hours'] ?? 0) as num).toDouble();
    final isActiveToday = log['is_active_today'] == true;
    final hasOpenSession = log['has_open_session'] == true ||
        (checkedIn && !checkedOut);
    final int liveElapsedSeconds =
        ((log['live_elapsed_seconds'] ?? 0) as num).toInt();
    final double hours = ((log['total_hours'] ?? 0) as num).toDouble();

    String formatTime(String? t) {
      if (t == null || t.isEmpty) return '-';
      return t.split('.')[0];
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.border),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: (checkedIn ? AppColors.success : AppColors.error)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    checkedIn ? Iconsax.tick_circle : Iconsax.close_circle,
                    color: checkedIn ? AppColors.success : AppColors.error,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _formatDate(log['date']?.toString()),
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14.5,
                            color: context.textPrimary),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 4,
                        runSpacing: 2,
                        children: [
                          if (checkedIn) ...[
                            Text(
                                'In: ${formatTime(log['check_in_time']?.toString())}',
                                style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.success,
                                    fontWeight: FontWeight.w700)),
                          ],
                          if (checkedIn && checkedOut)
                            const Text(' → ',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary)),
                          if (checkedOut) ...[
                            Text(
                                'Out: ${formatTime(log['check_out_time']?.toString())}',
                                style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.error,
                                    fontWeight: FontWeight.w700)),
                          ],
                          if (!checkedIn) ...[
                            const Text('Missed check-in',
                                style: TextStyle(
                                    fontSize: 12, color: AppColors.error)),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (isActiveToday)
                      LiveAttendanceTimer(
                        initialSeconds: liveElapsedSeconds,
                        anchorTime: fetchedAt,
                      )
                    else if (hasOpenSession) ...[
                      if (hours > 0) ...[
                        Text('${hours.toStringAsFixed(1)}h',
                            style: const TextStyle(
                                fontWeight: FontWeight.w900, fontSize: 16)),
                        const SizedBox(height: 3),
                      ],
                      const MissedCheckoutBadge(),
                    ] else
                      Text('${hours.toStringAsFixed(1)}h',
                          style: const TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 16)),
                    if (breakMinutes > 0)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: (isHighBreak
                                  ? AppColors.error
                                  : const Color(0xFF64748B))
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                          border: isHighBreak
                              ? Border.all(
                                  color: AppColors.error.withValues(alpha: 0.4))
                              : null,
                        ),
                        child: Text(
                          isHighBreak
                              ? 'High Break ${breakMinutes}m • Net ${netHours.toStringAsFixed(1)}h'
                              : 'Break ${breakMinutes}m • Net ${netHours.toStringAsFixed(1)}h',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: isHighBreak
                                ? AppColors.error
                                : context.textSecondary,
                          ),
                        ),
                      ),
                    if (isOvertime)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFFD97706).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color:
                                const Color(0xFFD97706).withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Iconsax.timer_1,
                                size: 11, color: Color(0xFFD97706)),
                            const SizedBox(width: 3),
                            Text(
                              'Overtime $overtimeLabel',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFFD97706),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (isAutoCheckedOut)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text('Auto Out',
                            style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: AppColors.primary)),
                      ),
                    if (isLateApproved)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF8B5CF6).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text('Late Approved',
                            style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF8B5CF6))),
                      ),
                    if (isRemote)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color:
                              const Color(0xFFF59E0B).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text('Remote',
                            style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFFF59E0B))),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatBox extends StatelessWidget {
  final String label, value;
  final IconData icon;
  final Color color;
  final bool isTight;
  const _StatBox(this.label, this.value, this.icon, this.color, this.isTight);

  @override
  Widget build(BuildContext context) {
    if (isTight) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 18),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.3,
                    color: context.textPrimary,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                    color: context.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CorrectionRequestTile extends StatefulWidget {
  final Map req;
  final bool isAdmin;
  final Future<void> Function(String action, String adminNote)? onAction;

  const CorrectionRequestTile({
    super.key,
    required this.req,
    required this.isAdmin,
    required this.onAction,
  });

  @override
  State<CorrectionRequestTile> createState() => _CorrectionRequestTileState();
}

class _CorrectionRequestTileState extends State<CorrectionRequestTile> {
  late final TextEditingController _noteCtrl;
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    _noteCtrl =
        TextEditingController(text: widget.req['admin_note']?.toString() ?? '');
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Color _statusColor(String? s) {
    switch (s?.toLowerCase()) {
      case 'approved':
        return AppColors.success;
      case 'rejected':
        return AppColors.error;
      default:
        return const Color(0xFFF59E0B);
    }
  }

  Future<void> _handleAction(String action) async {
    if (widget.onAction == null || _isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      await widget.onAction!(action, _noteCtrl.text.trim());
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = (widget.req['status'] as String? ?? 'pending').toLowerCase();
    final isPending = status == 'pending';
    final rawName = widget.req['employee_name']?.toString() ??
        widget.req['employee']?['full_name']?.toString() ??
        widget.req['employee']?['name']?.toString() ??
        '';
    final employeeName =
        (rawName.isNotEmpty && rawName != 'null') ? rawName : 'Employee';
    final employeeEmail = widget.req['employee_email']?.toString();
    final requestedDate = widget.req['requested_date']?.toString() ?? '-';
    final checkIn = widget.req['requested_check_in']?.toString();
    final checkOut = widget.req['requested_check_out']?.toString();
    final reason = widget.req['reason']?.toString() ?? '-';
    final adminNote = widget.req['admin_note']?.toString();
    final monthlyCount = widget.req['monthly_correction_count'];
    final maxFreeCorrections = widget.req['max_free_corrections'] ?? 2;
    final exceedsMonthlyLimit = widget.req['exceeds_monthly_limit'] == true;
    final countInt = monthlyCount is int
        ? monthlyCount
        : int.tryParse('${monthlyCount ?? 0}') ?? 0;
    final correctionWord = countInt == 1 ? 'correction' : 'corrections';
    final isDark = context.isDark;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isPending
              ? const Color(0xFFF59E0B).withValues(alpha: 0.35)
              : context.border,
          width: isPending ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header: Employee Name & Status Badge ─────────────────────────
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _statusColor(status).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  isPending
                      ? Iconsax.clock
                      : (status == 'approved'
                          ? Iconsax.tick_circle
                          : Iconsax.close_circle),
                  color: _statusColor(status),
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    Text(
                      employeeName,
                      style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          color: context.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (employeeEmail != null &&
                        employeeEmail.isNotEmpty &&
                        employeeEmail != 'null')
                      Text(
                        '($employeeEmail)',
                        style: const TextStyle(
                            fontSize: 11.5, color: AppColors.textSecondary),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _statusColor(status).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  status.toUpperCase(),
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: _statusColor(status)),
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),

          // ── Target Date & Monthly Correction Limit ────────────────────────
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Iconsax.calendar_1,
                      size: 14, color: AppColors.textSecondary),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      'Target Date: $requestedDate',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                        color: context.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              if (exceedsMonthlyLimit)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppColors.error.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Iconsax.warning_2,
                          size: 13, color: AppColors.error),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          '${monthlyCount ?? 0} $correctionWord this month (Limit: $maxFreeCorrections)',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else if (widget.isAdmin && monthlyCount != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    '$monthlyCount/$maxFreeCorrections this month',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                    ),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 12),

          // ── Requested Shift Times ─────────────────────────────────────────
          if (checkIn != null || checkOut != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.border),
              ),
              child: Wrap(
                spacing: 16,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (checkIn != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Iconsax.login,
                            size: 16, color: AppColors.success),
                        const SizedBox(width: 8),
                        Text(
                          'In: $checkIn',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary),
                        ),
                      ],
                    ),
                  if (checkOut != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Iconsax.logout,
                            size: 16, color: AppColors.primary),
                        const SizedBox(width: 8),
                        Text(
                          'Out: $checkOut',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // ── Reason Bubble ────────────────────────────────────────────────
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.border.withValues(alpha: 0.5)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Iconsax.note_text,
                    size: 16, color: AppColors.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    reason,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                      color: context.textPrimary.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // ── Existing Admin Note (if reviewed) ────────────────────────────
          if (!isPending && adminNote != null && adminNote.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(Iconsax.info_circle,
                    size: 14, color: AppColors.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Admin note: $adminNote',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ],

          // ── Admin Action Panel (for Pending requests) ────────────────────
          if (widget.isAdmin && isPending && widget.onAction != null) ...[
            const SizedBox(height: 16),
            Divider(color: context.border),
            const SizedBox(height: 12),
            TextField(
              controller: _noteCtrl,
              enabled: !_isProcessing,
              decoration: InputDecoration(
                labelText: 'Approval / Rejection Remark (Optional)',
                hintText: 'e.g. Approved due to network failure...',
                isDense: true,
                filled: true,
                fillColor: context.card,
                prefixIcon: const Icon(Iconsax.edit_2, size: 16),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap:
                        _isProcessing ? null : () => _handleAction('rejected'),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: const Color(0xFFEF4444), width: 1.5),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Iconsax.close_circle,
                              size: 18, color: Color(0xFFEF4444)),
                          SizedBox(width: 8),
                          Text(
                            'Reject Request',
                            style: TextStyle(
                              color: Color(0xFFEF4444),
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap:
                        _isProcessing ? null : () => _handleAction('approved'),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 22, vertical: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981),
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color:
                                const Color(0xFF10B981).withValues(alpha: 0.35),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_isProcessing)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.2, color: Colors.white),
                            )
                          else
                            const Icon(Iconsax.tick_circle,
                                size: 18, color: Colors.white),
                          const SizedBox(width: 8),
                          Text(
                            _isProcessing
                                ? 'Processing...'
                                : 'Approve & Update Attendance',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              fontSize: 13.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Overtime Request Card (Employee & Admin Review) ─────────────────────────

class OvertimeRequestTile extends StatefulWidget {
  final Map<String, dynamic> req;
  final bool isAdmin;
  final Future<void> Function(
      String action, int? approvedMinutes, String adminNote)? onAction;

  const OvertimeRequestTile({
    super.key,
    required this.req,
    required this.isAdmin,
    this.onAction,
  });

  @override
  State<OvertimeRequestTile> createState() => _OvertimeRequestTileState();
}

class _OvertimeRequestTileState extends State<OvertimeRequestTile> {
  late final TextEditingController _approvedMinsCtrl;
  final TextEditingController _noteCtrl = TextEditingController();
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    final requested = ((widget.req['requested_minutes'] ?? 0) as num).toInt();
    final clock = widget.req['clock_summary'] is Map
        ? widget.req['clock_summary'] as Map
        : const {};
    final hasCheckedOut = clock['has_checked_out'] == true;
    final policyEligible =
        ((clock['policy_eligible_minutes'] ?? 0) as num).toInt();
    final suggested = (hasCheckedOut &&
            policyEligible > 0 &&
            policyEligible < requested)
        ? policyEligible
        : requested;
    _approvedMinsCtrl = TextEditingController(text: '$suggested');
  }

  @override
  void dispose() {
    _approvedMinsCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  String _fmtMins(int mins) {
    if (mins <= 0) return '0m';
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  Future<void> _handleAction(String action) async {
    if (_isProcessing || widget.onAction == null) return;
    int? approvedMins;
    if (action == 'approved') {
      approvedMins = int.tryParse(_approvedMinsCtrl.text.trim());
      if (approvedMins == null || approvedMins < 1 || approvedMins > 720) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Approved minutes must be between 1 and 720.'),
            backgroundColor: AppColors.error,
          ),
        );
        return;
      }
    }
    setState(() => _isProcessing = true);
    try {
      await widget.onAction!(action, approvedMins, _noteCtrl.text.trim());
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = (widget.req['status'] ?? 'pending').toString();
    final isPending = status == 'pending';
    final isApproved = status == 'approved';
    final empName = (widget.req['employee_name'] ?? 'Employee').toString();
    final reqDate = (widget.req['requested_date'] ?? '').toString();
    final requestedMins =
        ((widget.req['requested_minutes'] ?? 0) as num).toInt();
    final approvedMins =
        ((widget.req['approved_minutes'] ?? 0) as num).toInt();
    final reason = (widget.req['reason'] ?? '').toString();
    final adminNote = widget.req['admin_note']?.toString();
    final reviewedBy = widget.req['reviewed_by_name']?.toString();
    final clock = widget.req['clock_summary'] is Map
        ? widget.req['clock_summary'] as Map
        : const {};
    final checkIn = clock['check_in_time']?.toString();
    final checkOut = clock['check_out_time']?.toString();
    final workedHours = (clock['worked_hours'] as num?)?.toDouble() ?? 0.0;
    final policyEligible =
        ((clock['policy_eligible_minutes'] ?? 0) as num).toInt();
    final policyWarning = clock['policy_warning']?.toString();

    final statusColor = isApproved
        ? const Color(0xFF10B981)
        : (status == 'rejected'
            ? const Color(0xFFEF4444)
            : const Color(0xFFF59E0B));

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isPending
              ? const Color(0xFFF59E0B).withValues(alpha: 0.45)
              : context.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Iconsax.clock, size: 18, color: statusColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.isAdmin
                          ? '$empName · ${_formatDate(reqDate, fallback: reqDate)}'
                          : _formatDate(reqDate, fallback: reqDate),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isApproved
                          ? 'Requested: ${_fmtMins(requestedMins)} · Approved: +${_fmtMins(approvedMins)}'
                          : 'Requested Overtime: +${_fmtMins(requestedMins)}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  status.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),

          // Clock & Policy Verification Strip (especially helpful for Admin)
          if (widget.isAdmin || checkIn != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text(
                        'Clock: ${checkIn?.split('.').first ?? '--:--'} → ${checkOut?.split('.').first ?? '--:--'}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: context.textPrimary,
                        ),
                      ),
                      Text(
                        'Worked: ${workedHours.toStringAsFixed(2)}h',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      Text(
                        'Policy Eligible: ${_fmtMins(policyEligible)}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: policyEligible > 0
                              ? const Color(0xFF10B981)
                              : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  if (policyWarning != null && policyWarning.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Iconsax.warning_2,
                            size: 14, color: Color(0xFFF59E0B)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            policyWarning,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFF59E0B),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],

          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.card.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Iconsax.message_text,
                    size: 14, color: AppColors.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    reason,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                      color: context.textPrimary.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ],
            ),
          ),

          if (!isPending &&
              ((adminNote != null && adminNote.isNotEmpty) ||
                  (reviewedBy != null && reviewedBy.isNotEmpty))) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Iconsax.info_circle,
                    size: 14, color: AppColors.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      if (reviewedBy != null && reviewedBy.isNotEmpty)
                        'Reviewed by $reviewedBy',
                      if (adminNote != null && adminNote.isNotEmpty)
                        'Note: $adminNote',
                    ].join(' · '),
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ],

          if (widget.isAdmin && isPending && widget.onAction != null) ...[
            const SizedBox(height: 14),
            Divider(color: context.border),
            const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(
                  width: 170,
                  child: TextField(
                    controller: _approvedMinsCtrl,
                    enabled: !_isProcessing,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Approve Mins',
                      isDense: true,
                      filled: true,
                      fillColor: context.card,
                      prefixIcon: const Icon(Iconsax.timer_1, size: 16),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _noteCtrl,
                    enabled: !_isProcessing,
                    decoration: InputDecoration(
                      labelText: 'Admin Note (Optional)',
                      hintText: 'e.g. Approved for deployment...',
                      isDense: true,
                      filled: true,
                      fillColor: context.card,
                      prefixIcon: const Icon(Iconsax.edit_2, size: 16),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap:
                        _isProcessing ? null : () => _handleAction('rejected'),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: const Color(0xFFEF4444), width: 1.4),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Iconsax.close_circle,
                              size: 17, color: Color(0xFFEF4444)),
                          SizedBox(width: 6),
                          Text(
                            'Reject',
                            style: TextStyle(
                              color: Color(0xFFEF4444),
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap:
                        _isProcessing ? null : () => _handleAction('approved'),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_isProcessing)
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          else
                            const Icon(Iconsax.tick_circle,
                                size: 17, color: Colors.white),
                          const SizedBox(width: 8),
                          Text(
                            _isProcessing ? 'Saving...' : 'Approve Overtime',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Late Arrival Request Card (Employee & Admin Review) ─────────────────────

class LateArrivalRequestTile extends StatefulWidget {
  final Map<String, dynamic> req;
  final bool isAdmin;
  final Future<void> Function(String action, String adminNote)? onAction;

  const LateArrivalRequestTile({
    super.key,
    required this.req,
    required this.isAdmin,
    this.onAction,
  });

  @override
  State<LateArrivalRequestTile> createState() => _LateArrivalRequestTileState();
}

class _LateArrivalRequestTileState extends State<LateArrivalRequestTile> {
  final TextEditingController _noteCtrl = TextEditingController();
  bool _isProcessing = false;

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  String _fmt12h(String? raw) {
    if (raw == null || raw.isEmpty) return '--:--';
    final parts = raw.split(':');
    if (parts.length < 2) return raw;
    final h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;
    final period = h >= 12 ? 'PM' : 'AM';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${m.toString().padLeft(2, '0')} $period';
  }

  Future<void> _handleAction(String action) async {
    if (_isProcessing || widget.onAction == null) return;
    setState(() => _isProcessing = true);
    try {
      await widget.onAction!(action, _noteCtrl.text.trim());
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = (widget.req['status'] ?? 'pending').toString();
    final isPending = status == 'pending';
    final isApproved = status == 'approved';
    final empName = (widget.req['employee_name'] ?? 'Employee').toString();
    final reqDate = (widget.req['requested_date'] ?? '').toString();
    final expectedTime = widget.req['expected_arrival_time']?.toString();
    final reason = (widget.req['reason'] ?? '').toString();
    final adminNote = widget.req['admin_note']?.toString();
    final reviewedBy = widget.req['reviewed_by_name']?.toString();
    final arrival = widget.req['arrival_summary'] is Map
        ? widget.req['arrival_summary'] as Map
        : const {};
    final comparisonNote = arrival['comparison_note']?.toString();
    final arrivedWithin = arrival['arrived_within_expected'];

    final statusColor = isApproved
        ? const Color(0xFF10B981)
        : (status == 'rejected'
            ? const Color(0xFFEF4444)
            : const Color(0xFF8B5CF6));

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isPending
              ? const Color(0xFF8B5CF6).withValues(alpha: 0.45)
              : context.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Iconsax.timer_pause, size: 18, color: statusColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.isAdmin
                          ? '$empName · ${_formatDate(reqDate, fallback: reqDate)}'
                          : _formatDate(reqDate, fallback: reqDate),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Expected Arrival: ${_fmt12h(expectedTime)}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  status.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),

          if (comparisonNote != null && comparisonNote.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Icon(
                    arrivedWithin == false
                        ? Iconsax.warning_2
                        : Iconsax.clock,
                    size: 14,
                    color: arrivedWithin == true
                        ? const Color(0xFF10B981)
                        : (arrivedWithin == false
                            ? const Color(0xFFF59E0B)
                            : AppColors.textSecondary),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      comparisonNote,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: arrivedWithin == false
                            ? const Color(0xFFF59E0B)
                            : context.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.card.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Iconsax.message_text,
                    size: 14, color: AppColors.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    reason,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                      color: context.textPrimary.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ],
            ),
          ),

          if (!isPending &&
              ((adminNote != null && adminNote.isNotEmpty) ||
                  (reviewedBy != null && reviewedBy.isNotEmpty))) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Iconsax.info_circle,
                    size: 14, color: AppColors.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      if (reviewedBy != null && reviewedBy.isNotEmpty)
                        'Reviewed by $reviewedBy',
                      if (adminNote != null && adminNote.isNotEmpty)
                        'Note: $adminNote',
                    ].join(' · '),
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ],

          if (widget.isAdmin && isPending && widget.onAction != null) ...[
            const SizedBox(height: 14),
            Divider(color: context.border),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              enabled: !_isProcessing,
              decoration: InputDecoration(
                labelText: 'Admin Note (Optional)',
                hintText: 'e.g. Approved, please make up missed shift hours...',
                isDense: true,
                filled: true,
                fillColor: context.card,
                prefixIcon: const Icon(Iconsax.edit_2, size: 16),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap:
                        _isProcessing ? null : () => _handleAction('rejected'),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: const Color(0xFFEF4444), width: 1.4),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Iconsax.close_circle,
                              size: 17, color: Color(0xFFEF4444)),
                          SizedBox(width: 6),
                          Text(
                            'Reject',
                            style: TextStyle(
                              color: Color(0xFFEF4444),
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap:
                        _isProcessing ? null : () => _handleAction('approved'),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_isProcessing)
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          else
                            const Icon(Iconsax.tick_circle,
                                size: 17, color: Colors.white),
                          const SizedBox(width: 8),
                          Text(
                            _isProcessing ? 'Saving...' : 'Approve Late Arrival',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
