import datetime as _py_dt
import nepali_datetime
from django.db.models import Q


_BASE_DAY = _py_dt.date(2000, 1, 1)


def format_time_12h(t: _py_dt.time | None) -> str:
    """Format a Python time object into readable 12-hour string like '09:00 AM'."""
    if t is None:
        return ""
    dt = _py_dt.datetime.combine(_BASE_DAY, t)
    return dt.strftime("%I:%M %p")


def format_overtime_label(minutes: int) -> str:
    """Format positive overtime minutes into a compact badge label like '+25m OT' or '+1h 15m OT'."""
    mins = int(minutes or 0)
    if mins <= 0:
        return ""
    if mins < 60:
        return f"+{mins}m OT"
    hours, rem = divmod(mins, 60)
    if rem == 0:
        return f"+{hours}h OT"
    return f"+{hours}h {rem}m OT"


def compute_overtime_minutes(
    actual_checkout: _py_dt.time | None,
    scheduled_checkout: _py_dt.time | None,
    grace_minutes: int = 10,
) -> int:
    """
    Returns overtime minutes when actual_checkout strictly exceeds
    scheduled_checkout + grace_minutes. Counts total extra time from
    scheduled_checkout (e.g., 5:25 PM checkout with 5:00 PM shift end
    and 10 min grace -> 25 minutes).
    """
    if actual_checkout is None or scheduled_checkout is None:
        return 0
    actual_dt = _py_dt.datetime.combine(_BASE_DAY, actual_checkout)
    scheduled_dt = _py_dt.datetime.combine(_BASE_DAY, scheduled_checkout)
    diff_seconds = (actual_dt - scheduled_dt).total_seconds()
    grace_seconds = max(0, int(grace_minutes if grace_minutes is not None else 10)) * 60
    if diff_seconds <= grace_seconds:
        return 0
    return max(1, int(diff_seconds // 60))


def is_within_check_in_window(
    now_time: _py_dt.time, org_settings
) -> tuple[bool, str | None]:
    """
    Validates whether `now_time` falls within [check_in_time, check_out_time]
    when `enforce_check_in_window` is enabled on OrganizationSettings.
    """
    if not org_settings or not getattr(org_settings, "enforce_check_in_window", False):
        return True, None
    start = getattr(org_settings, "check_in_time", None)
    end = getattr(org_settings, "check_out_time", None)
    if not start or not end:
        return True, None
    if start <= now_time <= end:
        return True, None
    return (
        False,
        (
            f"Check-in is only allowed between {format_time_12h(start)} and "
            f"{format_time_12h(end)}. Current time ({format_time_12h(now_time)}) "
            f"is outside the configured shift window."
        ),
    )


def _sync_auto_checkout_scope(
    org_settings,
    organization=None,
    employee=None,
    now_np=None,
    send_notifications: bool = True,
) -> int:
    """
    Deterministically auto-closes open CheckInOut sessions when org_settings
    is in 'auto' checkout_mode and scheduled check_out_time has passed.
    Race-safe via atomic conditional update (`check_out__isnull=True`).
    """
    if not org_settings:
        return 0
    if getattr(org_settings, "checkout_mode", "manual") != "auto":
        return 0
    scheduled_checkout = getattr(org_settings, "check_out_time", None)
    if scheduled_checkout is None:
        return 0

    now_np = now_np or nepali_datetime.datetime.now()
    today = now_np.date()
    now_time = now_np.time()

    enabled_since = getattr(org_settings, "auto_checkout_enabled_since", None)
    include_today = now_time >= scheduled_checkout
    include_past = bool(enabled_since and enabled_since < today)

    if not include_today and not include_past:
        return 0

    from attendance.models import CheckInOut

    date_filter = Q()
    if include_today:
        date_filter |= Q(attendance__date=today)
    if include_past:
        date_filter |= Q(attendance__date__gte=enabled_since, attendance__date__lt=today)

    qs = (
        CheckInOut.objects.filter(
            date_filter,
            check_in__isnull=False,
            check_out__isnull=True,
            check_in__lte=scheduled_checkout,
        )
        .select_related("attendance", "attendance__employee", "attendance__employee__user")
    )
    if employee is not None:
        qs = qs.filter(attendance__employee=employee)
    elif organization is not None:
        qs = qs.filter(attendance__organization=organization)
    else:
        qs = qs.filter(attendance__organization=org_settings.organization)

    closed_count = 0
    formatted_time = format_time_12h(scheduled_checkout)

    for cio in qs:
        updated = CheckInOut.objects.filter(
            pk=cio.pk, check_out__isnull=True
        ).update(
            check_out=scheduled_checkout,
            is_auto_checked_out=True,
            overtime_minutes=0,
        )
        if updated == 1:
            closed_count += 1
            # Auto-close any open break/activity for this employee on that day
            try:
                close_open_activities_for_employee(
                    cio.attendance.employee,
                    cio.attendance.date,
                    scheduled_checkout,
                    auto_closed=True,
                )
            except Exception:
                pass
            if send_notifications:
                try:
                    emp = cio.attendance.employee
                    if emp and emp.user:
                        from notification.fcm import notify_user

                        notify_user(
                            user=emp.user,
                            notification_type="attendance",
                            title="Automatic Check-Out",
                            body=(
                                f"You were automatically checked out at {formatted_time} "
                                f"for {cio.attendance.date}."
                            ),
                            reference_id=cio.attendance_id,
                        )
                except Exception:
                    pass

    return closed_count


def sync_auto_checkout_for_employee(
    employee, org_settings=None, now_np=None, send_notifications: bool = True
) -> int:
    if employee is None:
        return 0
    org = getattr(employee, "organization", None)
    if org_settings is None and org is not None:
        from organization.models import OrganizationSettings

        org_settings = OrganizationSettings.objects.filter(organization=org).first()
    return _sync_auto_checkout_scope(
        org_settings=org_settings,
        organization=org,
        employee=employee,
        now_np=now_np,
        send_notifications=send_notifications,
    )


def sync_auto_checkout_for_org(
    organization, org_settings=None, now_np=None, send_notifications: bool = True
) -> int:
    if organization is None:
        return 0
    if org_settings is None:
        from organization.models import OrganizationSettings

        org_settings = OrganizationSettings.objects.filter(
            organization=organization
        ).first()
    return _sync_auto_checkout_scope(
        org_settings=org_settings,
        organization=organization,
        employee=None,
        now_np=now_np,
        send_notifications=send_notifications,
    )


def close_open_activities_for_employee(
    employee, att_date, close_time, auto_closed: bool = True
) -> int:
    """
    Closes any active (end_time is None) WorkActivityLog for `employee` on `att_date`
    using `close_time` so breaks/activities never remain open past check-out.
    """
    if employee is None or att_date is None or close_time is None:
        return 0
    from attendance.models import WorkActivityLog

    open_logs = list(
        WorkActivityLog.objects.filter(
            employee=employee, date=att_date, end_time__isnull=True
        )
    )
    closed = 0
    for act in open_logs:
        act.close_at(close_time, auto_closed=auto_closed)
        closed += 1
    return closed


def serialize_work_activity(act, is_today: bool = False, now_time=None) -> dict:
    is_active = bool(act.end_time is None and is_today)
    if act.end_time is not None:
        elapsed_secs = act.compute_duration_seconds(now_time=act.end_time)
        duration_mins = int(act.duration_minutes or (elapsed_secs // 60))
    elif is_active and now_time is not None:
        elapsed_secs = act.compute_duration_seconds(now_time=now_time)
        duration_mins = int(elapsed_secs // 60)
    else:
        elapsed_secs = 0
        duration_mins = int(act.duration_minutes or 0)

    return {
        "id": act.id,
        "employee_id": act.employee_id,
        "employee_name": (
            act.employee.user.full_name
            if getattr(act, "employee", None) and getattr(act.employee, "user", None)
            else ""
        ),
        "date": str(act.date),
        "category": act.category,
        "category_label": act.category_label,
        "is_break": bool(act.is_break),
        "note": act.note or "",
        "start_time": str(act.start_time) if act.start_time else None,
        "end_time": str(act.end_time) if act.end_time else None,
        "duration_minutes": duration_mins,
        "elapsed_seconds": elapsed_secs,
        "is_active": is_active,
        "auto_closed": bool(act.auto_closed),
    }


def summarize_activities_for_day(
    activities,
    is_today: bool = False,
    now_time=None,
    max_daily_break_minutes: int = 60,
) -> dict:
    """
    Aggregates a day's WorkActivityLog entries into break_minutes,
    work_activity_minutes, active_activity, is_high_break, and serialized entries.
    """
    break_seconds = 0
    work_activity_seconds = 0
    active_activity = None
    serialized = []

    for act in activities:
        item = serialize_work_activity(act, is_today=is_today, now_time=now_time)
        serialized.append(item)
        secs = item["elapsed_seconds"] if item["is_active"] else item["duration_minutes"] * 60
        if item["is_break"]:
            break_seconds += secs
        else:
            work_activity_seconds += secs
        if item["is_active"]:
            active_activity = item

    break_minutes = int(break_seconds // 60)
    work_activity_minutes = int(work_activity_seconds // 60)
    threshold = int(max_daily_break_minutes if max_daily_break_minutes is not None else 60)
    is_high_break = bool(threshold > 0 and break_minutes > threshold)

    return {
        "break_minutes": break_minutes,
        "work_activity_minutes": work_activity_minutes,
        "max_daily_break_minutes": threshold,
        "is_high_break": is_high_break,
        "active_activity": active_activity,
        "activities": serialized,
    }

