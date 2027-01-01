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
  final int overtimeMinutes;
  final String overtimeLabel;
  final bool isRemote;
  final bool isLiveToday;
  final bool isMissedCheckout;
  final String? checkInTime;
  final String? checkOutTime;

  const _DailyPoint({
    required this.rawDate,
    required this.shortLabel,
    required this.dayOnlyLabel,
    required this.fullDateLabel,
    required this.grossHours,
    required this.netHours,
    required this.breakMinutes,
    required this.overtimeMinutes,
    required this.overtimeLabel,
    required this.isRemote,
    required this.isLiveToday,
    required this.isMissedCheckout,
    this.checkInTime,
    this.checkOutTime,
  });
}

class AttendanceAnalyticsChart extends StatefulWidget {
  final List dailyHistory;
  final String? shiftCheckInTime;
  final String? shiftCheckOutTime;
  final bool isCheckedIn;
  final int elapsedSecondsToday;
  final int todayBreakMinutes;
  final int overtimeMinutesToday;

  const AttendanceAnalyticsChart({
    super.key,
    required this.dailyHistory,
    this.shiftCheckInTime,
    this.shiftCheckOutTime,
    this.isCheckedIn = false,
    this.elapsedSecondsToday = 0,
    this.todayBreakMinutes = 0,
    this.overtimeMinutesToday = 0,
  });

  @override
  State<AttendanceAnalyticsChart> createState() =>
      _AttendanceAnalyticsChartState();
}

class _AttendanceAnalyticsChartState extends State<AttendanceAnalyticsChart> {
  bool _showFullMonth = false; // false = Last 7 Days, true = Full Month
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
      int otMins = ((raw['overtime_minutes'] ?? 0) as num).toInt();

      if (isActiveToday && widget.isCheckedIn) {
        final liveHrs = widget.elapsedSecondsToday / 3600.0;
        if (liveHrs > gross) {
          gross = liveHrs;
        }
        if (widget.todayBreakMinutes > breakMins) {
          breakMins = widget.todayBreakMinutes;
        }
        if (widget.overtimeMinutesToday > otMins) {
          otMins = widget.overtimeMinutesToday;
        }
        net = math.max(0.0, gross - (breakMins / 60.0));
      }

      final otLabelRaw = (raw['overtime_label'] ?? '').toString().trim();
      final otLabel =
          otLabelRaw.isNotEmpty ? otLabelRaw : (otMins > 0 ? '+${_fmtMins(otMins)} OT' : '');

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
          overtimeMinutes: otMins < 0 ? 0 : otMins,
          overtimeLabel: otLabel,
          isRemote: raw['is_remote'] == true,
          isLiveToday: isLive,
          isMissedCheckout: isMissedCheckout,
          checkInTime: checkInStr,
          checkOutTime: checkOutStr,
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
    final double avgHours = avgSource.isEmpty
        ? 0.0
        : avgSource.fold<double>(0.0, (s, p) => s + p.grossHours) /
            avgSource.length;
    final int totalBreaks =
        points.fold<int>(0, (s, p) => s + p.breakMinutes);
    final int totalOvertimeMins =
        points.fold<int>(0, (s, p) => s + p.overtimeMinutes);
    final int otDays = points.where((p) => p.overtimeMinutes > 0).length;
    final bool hasLivePoint = points.any((p) => p.isLiveToday);
    final bool hasMissedPoint = points.any((p) => p.isMissedCheckout);

    double maxVal = targetHours;
    for (final p in points) {
      if (p.grossHours > maxVal) maxVal = p.grossHours;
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
          // ── Header + Range Switcher ────────────────────────────────────────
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
                      'Daily Hours Analytics',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Hover any bar for net hours, breaks & overtime',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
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
          const SizedBox(height: 12),

          // ── Legend Strip ───────────────────────────────────────────────────
          Wrap(
            spacing: 14,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const _LegendDot(color: AppColors.success, label: 'Target Met'),
              const _LegendDot(color: AppColors.warning, label: 'Overtime'),
              const _LegendDot(color: AppColors.primary, label: 'Under Target'),
              if (hasLivePoint)
                const _LegendDot(color: AppColors.accent, label: 'In Progress'),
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
                    'Shift Target (${targetHours.toStringAsFixed(1)}h)',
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

          // ── Bar Chart Area ─────────────────────────────────────────────────
          if (points.isEmpty)
            Container(
              height: 196,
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
                    'Your daily hours chart will populate once you clock in.',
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
              height: 196,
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
                      color: context.border.withValues(alpha: 0.65),
                      strokeWidth: 1,
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  extraLinesData: ExtraLinesData(
                    horizontalLines: [
                      HorizontalLine(
                        y: targetHours,
                        color: AppColors.primary.withValues(alpha: 0.65),
                        strokeWidth: 1.5,
                        dashArray: [5, 4],
                        label: HorizontalLineLabel(
                          show: true,
                          alignment: Alignment.topRight,
                          padding: const EdgeInsets.only(right: 4, bottom: 2),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary.withValues(alpha: 0.85),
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
                        horizontal: 12,
                        vertical: 9,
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
                        final header = tags.isEmpty
                            ? p.fullDateLabel
                            : '${p.fullDateLabel}  [${tags.join(' • ')}]';

                        final lines = <TextSpan>[
                          if (p.isMissedCheckout)
                            const TextSpan(
                              text: '\nNo Check-Out recorded',
                              style: TextStyle(
                                color: Color(0xFFFCA5A5),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                height: 1.5,
                              ),
                            )
                          else
                            TextSpan(
                              text:
                                  '\nNet: ${p.netHours.toStringAsFixed(1)}h  •  Gross: ${p.grossHours.toStringAsFixed(1)}h',
                              style: const TextStyle(
                                color: Color(0xFFE2E8F0),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                height: 1.5,
                              ),
                            ),
                        ];

                        if (p.breakMinutes > 0) {
                          lines.add(
                            TextSpan(
                              text: '\nBreak: ${_fmtMins(p.breakMinutes)}',
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                height: 1.4,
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
                                height: 1.4,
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
                                  ? '\n$inStr → $outStr'
                                  : '\nIn at $inStr',
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                                height: 1.4,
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
                    final isTouched = i == _touchedIndex;
                    final bool hasOt = p.overtimeMinutes > 0;
                    final bool metTarget = p.grossHours >= targetHours;

                    final List<Color> gradientColors = p.isMissedCheckout
                        ? const [Color(0xFFEF4444), Color(0xFFDC2626)]
                        : (hasOt
                            ? const [Color(0xFFF59E0B), Color(0xFFD97706)]
                            : (metTarget
                                ? const [Color(0xFF10B981), Color(0xFF059669)]
                                : (p.isLiveToday
                                    ? const [
                                        Color(0xFF0EA5E9),
                                        Color(0xFF0284C7),
                                      ]
                                    : const [
                                        Color(0xFF6366F1),
                                        Color(0xFF4F46E5),
                                      ])));

                    final double displayY =
                        p.isMissedCheckout ? 0.45 : p.grossHours;

                    final double barWidth = points.length <= 7
                        ? 26
                        : (points.length <= 10
                            ? 20
                            : (points.length <= 16
                                ? 15
                                : (points.length <= 22 ? 11 : 8)));

                    return BarChartGroupData(
                      x: i,
                      barRods: [
                        BarChartRodData(
                          toY: displayY,
                          width: barWidth,
                          gradient: LinearGradient(
                            colors: gradientColors,
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                          ),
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
                                .withValues(alpha: isDark ? 0.55 : 0.75),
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

          // ── Bottom Mini Analytics Summary Strip ────────────────────────────
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                      label: 'Avg / Day',
                      value: '${avgHours.toStringAsFixed(1)}h',
                      color: AppColors.primary,
                    ),
                  ),
                  VerticalDivider(
                    width: 20,
                    thickness: 1,
                    color: context.border,
                  ),
                  Expanded(
                    child: _MiniMetric(
                      label: 'Total Breaks',
                      value: _fmtMins(totalBreaks),
                      color: AppColors.accent,
                    ),
                  ),
                  VerticalDivider(
                    width: 20,
                    thickness: 1,
                    color: context.border,
                  ),
                  Expanded(
                    child: _MiniMetric(
                      label: otDays > 0 ? 'Overtime ($otDays d)' : 'Overtime',
                      value: totalOvertimeMins > 0
                          ? '+${_fmtMins(totalOvertimeMins)}'
                          : '0m',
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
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
  final Color color;

  const _MiniMetric({
    required this.label,
    required this.value,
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
      ],
    );
  }
}
