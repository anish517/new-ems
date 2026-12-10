import 'dart:async';
import 'dart:ui' show FontFeature;
import 'package:material_ui/material_ui.dart';
import '../../../core/theme/app_theme.dart';

/// Lightweight, self-contained 1-second count-up timer for an active attendance
/// session. Anchored to [anchorTime] + [initialSeconds] from the backend so
/// client timezone differences or clock skew never cause negative or drifted
/// values, and scoped so only this badge rebuilds every second.
class LiveAttendanceTimer extends StatefulWidget {
  final int initialSeconds;
  final DateTime anchorTime;
  final bool heroStyle;

  const LiveAttendanceTimer({
    super.key,
    required this.initialSeconds,
    required this.anchorTime,
    this.heroStyle = false,
  });

  @override
  State<LiveAttendanceTimer> createState() => _LiveAttendanceTimerState();
}

class _LiveAttendanceTimerState extends State<LiveAttendanceTimer> {
  Timer? _timer;
  late int _elapsedSeconds;

  int _computeNowSeconds() {
    final delta = DateTime.now().difference(widget.anchorTime).inSeconds;
    final total = widget.initialSeconds + (delta > 0 ? delta : 0);
    return total < 0 ? 0 : total;
  }

  @override
  void initState() {
    super.initState();
    _elapsedSeconds = _computeNowSeconds();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _computeNowSeconds();
      if (next != _elapsedSeconds) {
        setState(() => _elapsedSeconds = next);
      }
    });
  }

  @override
  void didUpdateWidget(covariant LiveAttendanceTimer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSeconds != widget.initialSeconds ||
        oldWidget.anchorTime != widget.anchorTime) {
      _elapsedSeconds = _computeNowSeconds();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatHms(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    final s = safe % 60;
    return '${h.toString().padLeft(2, '0')}:'
        '${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final formatted = _formatHms(_elapsedSeconds);

    if (widget.heroStyle) {
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFF86EFAC),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Text(
              'LIVE  $formatted',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.4,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          formatted,
          style: const TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 15,
            color: AppColors.success,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 3),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 5,
                height: 5,
                decoration: const BoxDecoration(
                  color: AppColors.success,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              const Text(
                'LIVE',
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.success,
                  letterSpacing: 0.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Compact amber warning pill shown on past attendance logs that have an
/// unclosed session (missed check-out).
class MissedCheckoutBadge extends StatelessWidget {
  const MissedCheckoutBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
        ),
      ),
      child: const Text(
        'No Out',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          color: Color(0xFFD97706),
        ),
      ),
    );
  }
}
