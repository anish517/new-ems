import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/api_service.dart';
import '../constants/app_constants.dart';

class OrgSettings {
  final bool enableDailyPerformance;
  final bool enableInOfficeAttendance;
  final bool enableRemoteAttendance;
  final String checkoutMode; // 'manual' | 'auto'
  final bool enforceCheckInWindow;
  final String? checkInTime; // HH:MM:SS
  final String? checkOutTime; // HH:MM:SS
  final bool overtimeEnabled;
  final String overtimePolicyMode; // 'strict_checkin_and_shift' | 'full_shift_duration' | 'after_checkout_only'
  final int overtimeCheckInGraceMinutes;
  final int overtimeGraceMinutes;
  final bool deductBreaksFromOvertime;
  final bool requireOvertimeApproval;
  final int maxDailyBreakMinutes;
  final double? officeLatitude;
  final double? officeLongitude;
  final int allowedAttendanceRadius;
  final int maxFreeCorrectionsPerMonth;
  final double correctionPenaltyPoints;
  final bool countRejectedCorrections;

  const OrgSettings({
    this.enableDailyPerformance = true,
    this.enableInOfficeAttendance = true,
    this.enableRemoteAttendance = true,
    this.checkoutMode = 'auto',
    this.enforceCheckInWindow = false,
    this.checkInTime = '09:30:00',
    this.checkOutTime = '17:00:00',
    this.overtimeEnabled = true,
    this.overtimePolicyMode = 'strict_checkin_and_shift',
    this.overtimeCheckInGraceMinutes = 10,
    this.overtimeGraceMinutes = 10,
    this.deductBreaksFromOvertime = false,
    this.requireOvertimeApproval = true,
    this.maxDailyBreakMinutes = 60,
    this.officeLatitude,
    this.officeLongitude,
    this.allowedAttendanceRadius = 100,
    this.maxFreeCorrectionsPerMonth = 2,
    this.correctionPenaltyPoints = 0.5,
    this.countRejectedCorrections = false,
  });

  factory OrgSettings.fromJson(Map<String, dynamic> json) {
    return OrgSettings(
      enableDailyPerformance: json['enable_daily_performance'] ?? true,
      enableInOfficeAttendance: json['enable_in_office_attendance'] ?? true,
      enableRemoteAttendance: json['enable_remote_attendance'] ?? true,
      checkoutMode: (json['checkout_mode'] ?? 'auto').toString(),
      enforceCheckInWindow: json['enforce_check_in_window'] == true,
      checkInTime: json['check_in_time']?.toString(),
      checkOutTime: json['check_out_time']?.toString(),
      overtimeEnabled: json['overtime_enabled'] ?? true,
      overtimePolicyMode:
          (json['overtime_policy_mode'] ?? 'strict_checkin_and_shift')
              .toString(),
      overtimeCheckInGraceMinutes:
          (json['overtime_checkin_grace_minutes'] as num?)?.toInt() ?? 10,
      overtimeGraceMinutes:
          (json['overtime_grace_minutes'] as num?)?.toInt() ?? 10,
      deductBreaksFromOvertime: json['deduct_breaks_from_overtime'] == true,
      requireOvertimeApproval: json['require_overtime_approval'] ?? true,
      maxDailyBreakMinutes:
          (json['max_daily_break_minutes'] as num?)?.toInt() ?? 60,
      officeLatitude: json['office_latitude'] != null
          ? double.tryParse(json['office_latitude'].toString())
          : null,
      officeLongitude: json['office_longitude'] != null
          ? double.tryParse(json['office_longitude'].toString())
          : null,
      allowedAttendanceRadius: json['allowed_attendance_radius'] ?? 100,
      maxFreeCorrectionsPerMonth:
          (json['max_free_corrections_per_month'] as num?)?.toInt() ?? 2,
      correctionPenaltyPoints:
          (json['correction_penalty_points'] as num?)?.toDouble() ?? 0.5,
      countRejectedCorrections: json['count_rejected_corrections'] ?? false,
    );
  }
}

class OrgSettingsNotifier extends StateNotifier<OrgSettings> {
  OrgSettingsNotifier() : super(const OrgSettings()) {
    loadSettings();
  }

  Future<void> loadSettings() async {
    try {
      final token = await ApiService().getAccessToken();
      if (token == null || token.isEmpty) {
        return;
      }
      final res = await ApiService().get('${AppConstants.organizationBase}/settings/');
      if (res.data != null && res.data is Map<String, dynamic>) {
        state = OrgSettings.fromJson(res.data);
      }
    } catch (_) {}
  }

  void updateSettings(OrgSettings newSettings) {
    state = newSettings;
  }
}

final orgSettingsProvider =
    StateNotifierProvider<OrgSettingsNotifier, OrgSettings>((ref) {
  return OrgSettingsNotifier();
});
