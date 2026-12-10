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
