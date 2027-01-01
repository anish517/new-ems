import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:iconsax/iconsax.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nepali_utils/nepali_utils.dart';
import '../../../core/theme/app_theme.dart';

class _DailyPoint {
  final String rawDate;
  final String shortLabel;
  final String dayOnlyLabel;
  final String fullDateLabel;
  final double grossHours;
  final double netHours;
  final int breakMinutes;
  final int workActivityMinutes;
  final int overtimeMinutes;
  final String overtimeLabel;
  final bool isHighBreak;
  final bool isRemote;
  final bool isLiveToday;
  final bool isMissedCheckout;
  final String? checkInTime;
  final String? checkOutTime;
  final List<String> breakDetails;
  final List<String> workDetails;

  const _DailyPoint({
    required this.rawDate,
    required this.shortLabel,
    required this.dayOnlyLabel,
    required this.fullDateLabel,
    required this.grossHours,
    required this.netHours,
    required this.breakMinutes,
    required this.workActivityMinutes,
    required this.overtimeMinutes,
    required this.overtimeLabel,
    required this.isHighBreak,
    required this.isRemote,
    required this.isLiveToday,
    required this.isMissedCheckout,
    this.checkInTime,
    this.checkOutTime,
    this.breakDetails = const [],
    this.workDetails = const [],
  });
}

class AttendanceAnalyticsChart extends StatefulWidget {
  final List dailyHistory;
  final String? shiftCheckInTime;
  final String? shiftCheckOutTime;
  final bool isCheckedIn;
  final int elapsedSecondsToday;
  final int todayBreakMinutes;
  final int todayWorkActivityMinutes;
  final int overtimeMinutesToday;

  const AttendanceAnalyticsChart({
    super.key,
    required this.dailyHistory,
    this.shiftCheckInTime,
    this.shiftCheckOutTime,
    this.isCheckedIn = false,
    this.elapsedSecondsToday = 0,
    this.todayBreakMinutes = 0,
    this.todayWorkActivityMinutes = 0,
    this.overtimeMinutesToday = 0,
  });

  @override
  State<AttendanceAnalyticsChart> createState() =>
      _AttendanceAnalyticsChartState();
}

class _AttendanceAnalyticsChartState extends State<AttendanceAnalyticsChart> {
  bool _showFullMonth = false; // false = Last 7 Days, true = Full Month
  bool _showBreakdown = true; // true = Stacked Breakdown, false = Net Active Only
  int _touchedIndex = -1;

  static const _shortMonths = [
    '',
    'Bai',
    'Jes',
    'Ash',
    'Shr',
    'Bha',
    'Asw',
    'Kar',
    'Man',
    'Pou',
    'Mag',
    'Fal',
    'Cha',
  ];

  static const _fullMonths = [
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

  double _computeShiftTargetHours() {
    int? parseSeconds(String? raw) {
      if (raw == null || raw.trim().isEmpty) return null;
      final parts = raw.trim().split('.').first.split(':');
      if (parts.length < 2) return null;
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h == null || m == null) return null;
      return h * 3600 + m * 60;
    }

    final start = parseSeconds(widget.shiftCheckInTime);
    final end = parseSeconds(widget.shiftCheckOutTime);
    if (start != null && end != null && end > start) {
      final hrs = (end - start) / 3600.0;
      if (hrs >= 1.0 && hrs <= 16.0) return hrs;
    }
    return 7.5; // Default 09:30 AM – 05:00 PM
  }

  NepaliDateTime? _parseNepaliDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final clean = raw.trim();
    try {
      final datePart = clean.split('T').first.split(' ').first;
      final parts = datePart.split('-');
      if (parts.length == 3) {
        final y = int.parse(parts[0]);
        final m = int.parse(parts[1]);
        final d = int.parse(parts[2]);
        if (y > 2050) {
          return NepaliDateTime(y, m, d);
        }
        return DateTime(y, m, d).toNepaliDateTime();
      }
    } catch (_) {}
    try {
      return DateTime.parse(clean).toNepaliDateTime();
    } catch (_) {
      return null;
    }
  }

  String _fmtClock(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';
    final clean = raw.trim().split('.').first;
    final parts = clean.split(':');
    if (parts.length < 2) return clean;
    return '${parts[0].padLeft(2, '0')}:${parts[1].padLeft(2, '0')}';
  }

  String _fmtMins(int mins) {
    if (mins <= 0) return '0m';
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  List<_DailyPoint> _buildPoints() {
    final parsed = <_DailyPoint>[];
    for (final raw in widget.dailyHistory) {
      if (raw is! Map) continue;
      final dateStr = (raw['date'] ?? '').toString();
      final nd = _parseNepaliDate(dateStr);
      final dayStr = nd != null
          ? nd.day.toString().padLeft(2, '0')
          : dateStr.split('-').last;
      final shortLabel = nd != null
          ? '$dayStr ${_shortMonths[nd.month.clamp(1, 12)]}'
          : dayStr;
      final fullLabel = nd != null
          ? '$dayStr ${_fullMonths[nd.month.clamp(1, 12)]} ${nd.year}'
          : dateStr;

      final isActiveToday = raw['is_active_today'] == true;
      double gross = ((raw['total_hours'] ?? 0) as num).toDouble();
      double net =
          ((raw['net_hours'] ?? raw['total_hours'] ?? 0) as num).toDouble();
      int breakMins = ((raw['break_minutes'] ?? 0) as num).toInt();
      int workActMins = ((raw['work_activity_minutes'] ?? 0) as num).toInt();
      int otMins = ((raw['overtime_minutes'] ?? 0) as num).toInt();

      if (isActiveToday && widget.isCheckedIn) {
        final liveHrs = widget.elapsedSecondsToday / 3600.0;
        if (liveHrs > gross) gross = liveHrs;
        if (widget.todayBreakMinutes > breakMins) {
          breakMins = widget.todayBreakMinutes;
        }
        if (widget.todayWorkActivityMinutes > workActMins) {
          workActMins = widget.todayWorkActivityMinutes;
        }
        if (widget.overtimeMinutesToday > otMins) {
          otMins = widget.overtimeMinutesToday;
        }
        net = math.max(0.0, gross - (breakMins / 60.0));
      }

      // Extract per-category breakdown strings from activities list if available
      final breakDetails = <String>[];
      final workDetails = <String>[];
      final rawActs = raw['activities'];
      if (rawActs is List) {
        final breakByCat = <String, int>{};
        final workByCat = <String, int>{};
        for (final act in rawActs) {
          if (act is! Map) continue;
          final label =
              (act['category_label'] ?? act['category'] ?? 'Activity')
                  .toString();
          final mins = ((act['duration_minutes'] ?? 0) as num).toInt();
          if (mins <= 0) continue;
          if (act['is_break'] == true) {
            breakByCat[label] = (breakByCat[label] ?? 0) + mins;
          } else {
            workByCat[label] = (workByCat[label] ?? 0) + mins;
          }
        }
        breakByCat.forEach((k, v) => breakDetails.add('$k ${_fmtMins(v)}'));
        workByCat.forEach((k, v) => workDetails.add('$k ${_fmtMins(v)}'));
      }

      final otLabelRaw = (raw['overtime_label'] ?? '').toString().trim();
      final otLabel = otLabelRaw.isNotEmpty
          ? otLabelRaw
          : (otMins > 0 ? '+${_fmtMins(otMins)} OT' : '');

      final isLive = isActiveToday && widget.isCheckedIn;
      final checkInStr = raw['check_in_time']?.toString();
      final checkOutStr = raw['check_out_time']?.toString();
      final bool isMissedCheckout = !isLive &&
          gross <= 0.01 &&
          checkInStr != null &&
          checkInStr.isNotEmpty &&
          (checkOutStr == null || checkOutStr.isEmpty);

      parsed.add(
        _DailyPoint(
          rawDate: dateStr,
          shortLabel: shortLabel,
          dayOnlyLabel: dayStr,
          fullDateLabel: fullLabel,
          grossHours: gross < 0 ? 0 : gross,
          netHours: net < 0 ? 0 : net,
          breakMinutes: breakMins < 0 ? 0 : breakMins,
          workActivityMinutes: workActMins < 0 ? 0 : workActMins,
          overtimeMinutes: otMins < 0 ? 0 : otMins,
          overtimeLabel: otLabel,
          isHighBreak: raw['is_high_break'] == true,
          isRemote: raw['is_remote'] == true,
          isLiveToday: isLive,
          isMissedCheckout: isMissedCheckout,
          checkInTime: checkInStr,
          checkOutTime: checkOutStr,
          breakDetails: breakDetails,
          workDetails: workDetails,
        ),
      );
    }

    // Chronological order (oldest -> newest left-to-right)
    parsed.sort((a, b) => a.rawDate.compareTo(b.rawDate));

    if (!_showFullMonth && parsed.length > 7) {
      return parsed.sublist(parsed.length - 7);
    }
    return parsed;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final targetHours = _computeShiftTargetHours();
    final points = _buildPoints();

    final completedPoints = points
        .where((p) => !p.isLiveToday && !p.isMissedCheckout && p.grossHours > 0)
        .toList();
    final avgSource = completedPoints.isNotEmpty
        ? completedPoints
        : points.where((p) => p.grossHours > 0).toList();
    final double avgNetHours = avgSource.isEmpty
        ? 0.0
        : avgSource.fold<double>(0.0, (s, p) => s + p.netHours) /
            avgSource.length;
    final double avgGrossHours = avgSource.isEmpty
        ? 0.0
        : avgSource.fold<double>(0.0, (s, p) => s + p.grossHours) /
            avgSource.length;

    final int totalWorkActMins =
        points.fold<int>(0, (s, p) => s + p.workActivityMinutes);
    final int totalBreakMins =
        points.fold<int>(0, (s, p) => s + p.breakMinutes);
    final int totalOvertimeMins =
        points.fold<int>(0, (s, p) => s + p.overtimeMinutes);
    final int otDays = points.where((p) => p.overtimeMinutes > 0).length;
    final int highBreakDays = points.where((p) => p.isHighBreak).length;

    final bool hasLivePoint = points.any((p) => p.isLiveToday);
    final bool hasMissedPoint = points.any((p) => p.isMissedCheckout);
    final bool hasOvertime = totalOvertimeMins > 0;

    double maxVal = targetHours;
    for (final p in points) {
      final h = _showBreakdown ? p.grossHours : p.netHours;
      if (h > maxVal) maxVal = h;
    }
    final double maxY = math.max(8.0, ((maxVal + 1.2) / 2.0).ceil() * 2.0);
    final double yInterval = maxY <= 10 ? 2.0 : (maxY <= 15 ? 3.0 : 4.0);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: context.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header + Dual Controls ─────────────────────────────────────────
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Iconsax.chart_21,
                  color: AppColors.primary,
                  size: 19,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Work & Activity Analytics',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _showBreakdown
                          ? 'Stacked core work, work activities, breaks & overtime'
                          : 'Net active working hours (breaks excluded)',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: context.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  // Breakdown vs Net toggle
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: context.card,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: context.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _RangePill(
                          label: 'Stacked',
                          selected: _showBreakdown,
                          onTap: () => setState(() {
                            _showBreakdown = true;
                            _touchedIndex = -1;
                          }),
                        ),
                        _RangePill(
                          label: 'Net Only',
                          selected: !_showBreakdown,
                          onTap: () => setState(() {
                            _showBreakdown = false;
                            _touchedIndex = -1;
                          }),
                        ),
                      ],
                    ),
                  ),
                  // 7 Days vs Month toggle
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: context.card,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: context.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _RangePill(
                          label: '7 Days',
                          selected: !_showFullMonth,
                          onTap: () => setState(() {
                            _showFullMonth = false;
                            _touchedIndex = -1;
                          }),
                        ),
                        _RangePill(
                          label: 'Month',
                          selected: _showFullMonth,
                          onTap: () => setState(() {
                            _showFullMonth = true;
                            _touchedIndex = -1;
                          }),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),

          // ── Semantic Legend Strip ──────────────────────────────────────────
          Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const _LegendDot(color: AppColors.success, label: 'Target Met'),
              const _LegendDot(color: AppColors.primary, label: 'Core Work'),
              if (_showBreakdown) ...[
                const _LegendDot(
                  color: Color(0xFF8B5CF6),
                  label: 'Work Activity',
                ),
                const _LegendDot(
                  color: Color(0xFFFB7185),
                  label: 'Breaks',
                ),
              ],
              if (hasOvertime)
                const _LegendDot(color: AppColors.warning, label: 'Overtime'),
              if (hasLivePoint)
                const _LegendDot(color: AppColors.accent, label: 'Live'),
              if (hasMissedPoint)
                const _LegendDot(color: AppColors.error, label: 'No Out'),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 14,
                    height: 2,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Target (${targetHours.toStringAsFixed(1)}h)',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Stacked Bar Chart Area ─────────────────────────────────────────
          if (points.isEmpty)
            Container(
              height: 204,
              width: double.infinity,
              decoration: BoxDecoration(
                color: context.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.border),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Iconsax.chart_21,
                      size: 24,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'No attendance logs for this period yet',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Your work, activity & break analytics will populate once you clock in.',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            )
          else
            SizedBox(
              height: 204,
              child: BarChart(
                BarChartData(
                  maxY: maxY,
                  alignment: points.length <= 4
                      ? BarChartAlignment.spaceEvenly
                      : BarChartAlignment.spaceAround,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: yInterval,
                    getDrawingHorizontalLine: (value) => FlLine(
                      color: context.border.withValues(alpha: 0.55),
                      strokeWidth: 1,
                      dashArray: [3, 3],
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  extraLinesData: ExtraLinesData(
                    horizontalLines: [
                      HorizontalLine(
                        y: targetHours,
                        color: AppColors.primary.withValues(alpha: 0.65),
                        strokeWidth: 1.4,
                        dashArray: [5, 4],
                        label: HorizontalLineLabel(
                          show: true,
                          alignment: Alignment.topRight,
                          padding: const EdgeInsets.only(right: 4, bottom: 2),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary.withValues(alpha: 0.9),
                          ),
                          labelResolver: (_) =>
                              '${targetHours.toStringAsFixed(1)}h target',
                        ),
                      ),
                    ],
                  ),
                  barTouchData: BarTouchData(
                    enabled: true,
                    touchCallback: (event, response) {
                      if (!event.isInterestedForInteractions ||
                          response == null ||
                          response.spot == null) {
                        if (_touchedIndex != -1) {
                          setState(() => _touchedIndex = -1);
                        }
                        return;
                      }
                      final idx = response.spot!.touchedBarGroupIndex;
                      if (_touchedIndex != idx) {
                        setState(() => _touchedIndex = idx);
                      }
                    },
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipColor: (_) => const Color(0xFF0F172A),
                      tooltipRoundedRadius: 12,
                      tooltipPadding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 10,
                      ),
                      tooltipMargin: 10,
                      fitInsideHorizontally: true,
                      fitInsideVertically: true,
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        if (groupIndex < 0 || groupIndex >= points.length) {
                          return null;
                        }
                        final p = points[groupIndex];
                        final tags = <String>[];
                        if (p.isLiveToday) tags.add('Live');
                        if (p.isMissedCheckout) tags.add('No Out');
                        if (p.isRemote) tags.add('WFH');
                        if (p.isHighBreak) tags.add('High Break');
                        final header = tags.isEmpty
                            ? p.fullDateLabel
                            : '${p.fullDateLabel}  [${tags.join(' • ')}]';

                        final lines = <TextSpan>[];
                        if (p.isMissedCheckout) {
                          lines.add(
                            const TextSpan(
                              text: '\nNo Check-Out recorded',
                              style: TextStyle(
                                color: Color(0xFFFCA5A5),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                height: 1.5,
                              ),
                            ),
                          );
                        } else {
                          lines.add(
                            TextSpan(
                              text:
                                  '\nNet Active: ${p.netHours.toStringAsFixed(1)}h  •  Gross: ${p.grossHours.toStringAsFixed(1)}h',
                              style: const TextStyle(
                                color: Color(0xFFE2E8F0),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                height: 1.5,
                              ),
                            ),
                          );
                        }

                        if (p.workActivityMinutes > 0) {
                          final detail = p.workDetails.isNotEmpty
                              ? ' (${p.workDetails.join(', ')})'
                              : '';
                          lines.add(
                            TextSpan(
                              text:
                                  '\nWork Activity: ${_fmtMins(p.workActivityMinutes)}$detail',
                              style: const TextStyle(
                                color: Color(0xFFC4B5FD),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                height: 1.45,
                              ),
                            ),
                          );
                        }

                        if (p.breakMinutes > 0) {
                          final detail = p.breakDetails.isNotEmpty
                              ? ' (${p.breakDetails.join(', ')})'
                              : '';
                          lines.add(
                            TextSpan(
                              text:
                                  '\nBreaks: ${_fmtMins(p.breakMinutes)}$detail',
                              style: TextStyle(
                                color: p.isHighBreak
                                    ? const Color(0xFFFCA5A5)
                                    : const Color(0xFFFDA4AF),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                height: 1.45,
                              ),
                            ),
                          );
                        }

                        if (p.overtimeMinutes > 0) {
                          lines.add(
                            TextSpan(
                              text: '\nOvertime: ${p.overtimeLabel}',
                              style: const TextStyle(
                                color: Color(0xFFFBBF24),
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                height: 1.45,
                              ),
                            ),
                          );
                        }

                        final inStr = _fmtClock(p.checkInTime);
                        final outStr = _fmtClock(p.checkOutTime);
                        if (inStr.isNotEmpty) {
                          lines.add(
                            TextSpan(
                              text: outStr.isNotEmpty
                                  ? '\nShift log: $inStr → $outStr'
                                  : '\nClocked in at $inStr',
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                                height: 1.45,
                              ),
                            ),
                          );
                        }

                        return BarTooltipItem(
                          header,
                          const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                          textAlign: TextAlign.left,
                          children: lines,
                        );
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 34,
                        interval: yInterval,
                        getTitlesWidget: (val, meta) {
                          if (val > maxY) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Text(
                              '${val.toInt()}h',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: context.textSecondary,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        getTitlesWidget: (val, meta) {
                          final idx = val.toInt();
                          if (idx < 0 || idx >= points.length) {
                            return const SizedBox.shrink();
                          }
                          final step = points.length > 18
                              ? 3
                              : (points.length > 10 ? 2 : 1);
                          if (idx % step != 0 && idx != points.length - 1) {
                            return const SizedBox.shrink();
                          }
                          final p = points[idx];
                          final isSelected = idx == _touchedIndex;
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              _showFullMonth && points.length > 8
                                  ? p.dayOnlyLabel
                                  : p.shortLabel,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: isSelected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: isSelected
                                    ? context.textPrimary
                                    : context.textSecondary,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  barGroups: List.generate(points.length, (i) {
                    final p = points[i];
                    final isAnyHovered = _touchedIndex != -1;
                    final isTouched = i == _touchedIndex;
                    final double dimAlpha =
                        isAnyHovered && !isTouched ? 0.42 : 1.0;

                    final double barWidth = points.length <= 7
                        ? 26
                        : (points.length <= 10
                            ? 20
                            : (points.length <= 16
                                ? 15
                                : (points.length <= 22 ? 11 : 8)));

                    if (p.isMissedCheckout) {
                      return BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: 0.45,
                            width: barWidth,
                            color: AppColors.error.withValues(alpha: dimAlpha),
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                            ),
                            backDrawRodData: BackgroundBarChartRodData(
                              show: true,
                              toY: maxY,
                              color: context.card
                                  .withValues(alpha: isDark ? 0.5 : 0.7),
                            ),
                          ),
                        ],
                      );
                    }

                    final bool metTarget = p.grossHours >= targetHours;
                    final Color coreColor = (metTarget
                            ? AppColors.success
                            : (p.isLiveToday
                                ? AppColors.accent
                                : AppColors.primary))
                        .withValues(alpha: dimAlpha);

                    if (!_showBreakdown) {
                      // Clean Net Active Hours Only mode
                      return BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: p.netHours,
                            width: barWidth,
                            color: coreColor,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                            ),
                            borderSide: isTouched
                                ? BorderSide(
                                    color: context.textPrimary
                                        .withValues(alpha: 0.35),
                                    width: 1.5,
                                  )
                                : BorderSide.none,
                            backDrawRodData: BackgroundBarChartRodData(
                              show: true,
                              toY: maxY,
                              color: context.card
                                  .withValues(alpha: isDark ? 0.5 : 0.7),
                            ),
                          ),
                        ],
                      );
                    }

                    // Stacked Breakdown: Core Work + Work Activity + Breaks + Overtime
                    final double totalY = p.grossHours;
                    final double otHrs = math.min(
                      totalY,
                      p.overtimeMinutes / 60.0,
                    );
                    final double nonOtTotal = math.max(0.0, totalY - otHrs);
                    final double breakHrs = math.min(
                      nonOtTotal,
                      p.breakMinutes / 60.0,
                    );
                    final double activeNonOt =
                        math.max(0.0, nonOtTotal - breakHrs);
                    final double workActHrs = math.min(
                      activeNonOt,
                      p.workActivityMinutes / 60.0,
                    );
                    final double coreHrs =
                        math.max(0.0, activeNonOt - workActHrs);

                    final stackItems = <BarChartRodStackItem>[];
                    double cursor = 0.0;

                    if (coreHrs > 0) {
                      stackItems.add(
                        BarChartRodStackItem(
                          cursor,
                          cursor + coreHrs,
                          coreColor,
                        ),
                      );
                      cursor += coreHrs;
                    }
                    if (workActHrs > 0) {
                      stackItems.add(
                        BarChartRodStackItem(
                          cursor,
                          cursor + workActHrs,
                          const Color(0xFF8B5CF6).withValues(alpha: dimAlpha),
                        ),
                      );
                      cursor += workActHrs;
                    }
                    if (breakHrs > 0) {
                      final brkColor = (p.isHighBreak
                              ? AppColors.error
                              : const Color(0xFFFB7185))
                          .withValues(alpha: dimAlpha);
                      stackItems.add(
                        BarChartRodStackItem(
                          cursor,
                          cursor + breakHrs,
                          brkColor,
                        ),
                      );
                      cursor += breakHrs;
                    }
                    if (otHrs > 0) {
                      stackItems.add(
                        BarChartRodStackItem(
                          cursor,
                          totalY,
                          AppColors.warning.withValues(alpha: dimAlpha),
                        ),
                      );
                    }

                    return BarChartGroupData(
                      x: i,
                      barRods: [
                        BarChartRodData(
                          toY: totalY,
                          width: barWidth,
                          color: coreColor,
                          rodStackItems: stackItems,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(6),
                          ),
                          borderSide: isTouched
                              ? BorderSide(
                                  color: context.textPrimary
                                      .withValues(alpha: 0.35),
                                  width: 1.5,
                                )
                              : BorderSide.none,
                          backDrawRodData: BackgroundBarChartRodData(
                            show: true,
                            toY: maxY,
                            color: context.card
                                .withValues(alpha: isDark ? 0.5 : 0.7),
                          ),
                        ),
                      ],
                    );
                  }),
                ),
                swapAnimationDuration: const Duration(milliseconds: 280),
                swapAnimationCurve: Curves.easeOutCubic,
              ),
            ),

          const SizedBox(height: 14),

          // ── 4-Column Executive Analytics Footer Strip ──────────────────────
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: context.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.border),
            ),
            child: IntrinsicHeight(
              child: Row(
                children: [
                  Expanded(
                    child: _MiniMetric(
                      label: 'Avg Net / Day',
                      value: '${avgNetHours.toStringAsFixed(1)}h',
                      hint: 'Gross ${avgGrossHours.toStringAsFixed(1)}h',
                      color: AppColors.primary,
                    ),
                  ),
                  VerticalDivider(
                    width: 18,
                    thickness: 1,
                    color: context.border,
                  ),
                  Expanded(
                    child: _MiniMetric(
                      label: 'Work Activity',
                      value: _fmtMins(totalWorkActMins),
                      hint: 'Meetings / Field',
                      color: const Color(0xFF8B5CF6),
                    ),
                  ),
                  VerticalDivider(
                    width: 18,
                    thickness: 1,
                    color: context.border,
                  ),
                  Expanded(
                    child: _MiniMetric(
                      label: highBreakDays > 0
                          ? 'Breaks ($highBreakDays high)'
                          : 'Total Breaks',
                      value: _fmtMins(totalBreakMins),
                      hint: 'Lunch / Tea',
                      color: highBreakDays > 0
                          ? AppColors.error
                          : const Color(0xFFFB7185),
                    ),
                  ),
                  VerticalDivider(
                    width: 18,
                    thickness: 1,
                    color: context.border,
                  ),
                  Expanded(
                    child: _MiniMetric(
                      label: otDays > 0 ? 'Overtime ($otDays d)' : 'Overtime',
                      value: totalOvertimeMins > 0
                          ? '+${_fmtMins(totalOvertimeMins)}'
                          : '0m',
                      hint: otDays > 0 ? 'Extra logged' : 'Within shift',
                      color: totalOvertimeMins > 0
                          ? AppColors.warning
                          : context.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RangePill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _RangePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? context.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 6,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected ? AppColors.primary : context.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: context.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _MiniMetric extends StatelessWidget {
  final String label;
  final String value;
  final String? hint;
  final Color color;

  const _MiniMetric({
    required this.label,
    required this.value,
    this.hint,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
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
            color: color,
          ),
        ),
        if (hint != null) ...[
          const SizedBox(height: 1),
          Text(
            hint!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: context.textSecondary.withValues(alpha: 0.8),
            ),
          ),
        ],
      ],
    );
  }
}
