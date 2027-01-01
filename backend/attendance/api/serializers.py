import nepali_datetime
from rest_framework import serializers

from organization.models import Employee
from attendance.models import (
    CheckInOut,
    Attendance,
    RemoteWorkPermission,
    RemoteWorkRequest,
    AttendanceCorrectionRequest,
    OvertimeRequest,
    LateArrivalRequest,
    WorkActivityLog,
)


class CheckInOutSerializer(serializers.ModelSerializer):
    class Meta:
        model = CheckInOut
        fields = ['id', 'check_in', 'check_out', 'is_auto_checked_out', 'overtime_minutes']
        order_by = 'id'


class WorkActivityLogSerializer(serializers.ModelSerializer):
    employee_name = serializers.SerializerMethodField()
    category_label = serializers.CharField(read_only=True)
    date = serializers.SerializerMethodField()

    class Meta:
        model = WorkActivityLog
        fields = [
            'id',
            'employee',
            'employee_name',
            'date',
            'category',
            'category_label',
            'is_break',
            'note',
            'start_time',
            'end_time',
            'duration_minutes',
            'auto_closed',
            'created_at',
        ]
        read_only_fields = [
            'id',
            'employee',
            'employee_name',
            'date',
            'category_label',
            'is_break',
            'start_time',
            'end_time',
            'duration_minutes',
            'auto_closed',
            'created_at',
        ]

    def get_employee_name(self, obj):
        if obj.employee and obj.employee.user:
            return obj.employee.user.full_name
        return ''

    def get_date(self, obj):
        return str(obj.date) if obj.date else None


class EmployeeSerializer(serializers.ModelSerializer):
    first_name = serializers.CharField(
        source='user.first_name', read_only=True)
    last_name = serializers.CharField(source='user.last_name', read_only=True)
    email = serializers.CharField(source='user.email', read_only=True)

    class Meta:
        model = Employee
        fields = ['id', 'first_name', 'last_name', 'email']


class AttendanceSerializer(serializers.ModelSerializer):
    check_ins_outs = CheckInOutSerializer(many=True, read_only=True)
    employee = EmployeeSerializer()
    total_working_hours = serializers.SerializerMethodField()

    class Meta:
        model = Attendance
        fields = ['id', 'date', 'employee', 'is_remote',
                  'check_in_lat', 'check_in_lng', 'check_in_photo',
                  'check_out_lat', 'check_out_lng', 'check_out_photo',
                  'check_ins_outs', 'total_working_hours']

    def get_total_working_hours(self, obj):
        return obj.total_working_hours


def _parse_bs_date_str(value, field_label='Date'):
    if value is None or (isinstance(value, str) and not value.strip()):
        return None
    if isinstance(value, nepali_datetime.date):
        return value
    raw = str(value).strip().replace('/', '-')
    parts = raw.split('-')
    if len(parts) != 3:
        raise serializers.ValidationError(f'Invalid {field_label} format. Expected YYYY-MM-DD (B.S.).')
    try:
        y, m, d = map(int, parts)
        return nepali_datetime.date(y, m, d)
    except (TypeError, ValueError):
        raise serializers.ValidationError(f'Invalid Nepali {field_label}. Please provide a valid B.S. date (YYYY-MM-DD).')


class RemoteWorkPermissionSerializer(serializers.ModelSerializer):
    remote_status = serializers.SerializerMethodField()
    from_date = serializers.SerializerMethodField()
    to_date = serializers.SerializerMethodField()

    class Meta:
        model = RemoteWorkPermission
        fields = ['id', 'employee', 'is_allowed', 'remote_lat', 'remote_lng', 'from_date', 'to_date', 'remote_status']

    def get_remote_status(self, obj):
        return obj.get_status()

    def get_from_date(self, obj):
        return str(obj.from_date) if obj.from_date else None

    def get_to_date(self, obj):
        return str(obj.to_date) if obj.to_date else None


class RemoteWorkRequestSerializer(serializers.ModelSerializer):
    employee_name = serializers.SerializerMethodField()
    employee_email = serializers.SerializerMethodField()
    from_date = serializers.CharField(required=True, allow_blank=False)
    to_date = serializers.CharField(required=True, allow_blank=False)

    class Meta:
        model = RemoteWorkRequest
        fields = '__all__'
        read_only_fields = ['employee', 'status', 'created_at']

    def to_representation(self, instance):
        data = super().to_representation(instance)
        data['from_date'] = str(instance.from_date) if instance.from_date else None
        data['to_date'] = str(instance.to_date) if instance.to_date else None
        return data

    def validate_latitude(self, value):
        if value is None or not (-90.0 <= float(value) <= 90.0):
            raise serializers.ValidationError('Latitude must be between -90 and 90.')
        return float(value)

    def validate_longitude(self, value):
        if value is None or not (-180.0 <= float(value) <= 180.0):
            raise serializers.ValidationError('Longitude must be between -180 and 180.')
        return float(value)

    def validate_from_date(self, value):
        return _parse_bs_date_str(value, 'From Date')

    def validate_to_date(self, value):
        return _parse_bs_date_str(value, 'To Date')

    def validate(self, attrs):
        if attrs.get('latitude') == 0.0 and attrs.get('longitude') == 0.0:
            raise serializers.ValidationError('Valid non-zero GPS coordinates are required.')
        from_date = attrs.get('from_date')
        to_date = attrs.get('to_date')
        if not from_date or not to_date:
            raise serializers.ValidationError('Both From Date and To Date (B.S.) are required for remote work requests.')
        if to_date < from_date:
            raise serializers.ValidationError({'to_date': 'To Date cannot be earlier than From Date.'})
        today = nepali_datetime.date.today()
        if to_date < today:
            raise serializers.ValidationError({'to_date': 'To Date cannot be in the past.'})
        return attrs

    def get_employee_name(self, obj):
        if not obj.employee:
            return 'Employee'
        if obj.employee.user:
            name = getattr(obj.employee.user, 'full_name', '')
            if name and name.strip():
                return name.strip()
            first = obj.employee.user.first_name or ''
            last = obj.employee.user.last_name or ''
            full = f"{first} {last}".strip()
            if full:
                return full
            return obj.employee.user.email
        return f"Employee #{obj.employee.id}"

    def get_employee_email(self, obj):
        if obj.employee and obj.employee.user:
            return obj.employee.user.email
        return ''


def get_monthly_correction_stats(employee, nepali_year=None, nepali_month=None, org_settings=None):
    from calendar_app.utilities import total_days_in_month
    from organization.models import OrganizationSettings

    today = nepali_datetime.date.today()
    try:
        year = int(nepali_year) if nepali_year is not None else today.year
    except (TypeError, ValueError):
        year = today.year
    try:
        month = int(nepali_month) if nepali_month is not None else today.month
    except (TypeError, ValueError):
        month = today.month
    if not (1 <= month <= 12):
        month = today.month

    if org_settings is None and employee is not None:
        org = getattr(employee, 'organization', None)
        if org:
            org_settings = OrganizationSettings.objects.filter(organization=org).first()

    max_free = getattr(org_settings, 'max_free_corrections_per_month', 2) if org_settings else 2
    penalty_per_extra = float(getattr(org_settings, 'correction_penalty_points', 0.5)) if org_settings else 0.5
    count_rejected = bool(getattr(org_settings, 'count_rejected_corrections', False)) if org_settings else False

    count = 0
    if employee is not None:
        last_day = total_days_in_month(year, month)
        start_bs = nepali_datetime.date(year, month, 1)
        end_bs = nepali_datetime.date(year, month, last_day)
        qs = AttendanceCorrectionRequest.objects.filter(
            employee=employee,
            requested_date__gte=start_bs,
            requested_date__lte=end_bs,
        )
        if not count_rejected:
            qs = qs.exclude(status='rejected')
        count = qs.count()

    will_exceed_on_next = count >= max_free
    exceeds_limit = count > max_free
    excess_count = max(0, count - max_free)
    next_excess_count = max(0, (count + 1) - max_free)
    estimated_penalty = round(excess_count * penalty_per_extra, 2)
    next_estimated_penalty = round(next_excess_count * penalty_per_extra, 2)

    warning_message = None
    if will_exceed_on_next:
        warning_message = (
            f"You have already submitted {count} attendance correction(s) this month "
            f"(free limit: {max_free}). Submitting multiple attendance corrections will decrease your performance score."
        )

    return {
        "nepali_year": year,
        "nepali_month": month,
        "count": count,
        "max_free": max_free,
        "will_exceed_on_next": will_exceed_on_next,
        "exceeds_limit": exceeds_limit,
        "excess_count": excess_count,
        "penalty_per_extra": penalty_per_extra,
        "estimated_penalty": estimated_penalty,
        "next_estimated_penalty": next_estimated_penalty,
        "count_rejected_corrections": count_rejected,
        "warning_message": warning_message,
    }


class AttendanceCorrectionRequestSerializer(serializers.ModelSerializer):
    employee_name = serializers.SerializerMethodField()
    employee_email = serializers.SerializerMethodField()
    employee_id = serializers.IntegerField(source='employee.id', read_only=True)
    status_display = serializers.CharField(source='get_status_display', read_only=True)
    reviewed_by_name = serializers.SerializerMethodField()
    requested_date = serializers.CharField()
    monthly_correction_count = serializers.SerializerMethodField()
    max_free_corrections = serializers.SerializerMethodField()
    exceeds_monthly_limit = serializers.SerializerMethodField()
    estimated_penalty = serializers.SerializerMethodField()
    performance_warning = serializers.SerializerMethodField()

    class Meta:
        model = AttendanceCorrectionRequest
        fields = [
            'id', 'employee', 'employee_id', 'employee_name', 'employee_email',
            'requested_date', 'requested_check_in', 'requested_check_out',
            'reason', 'status', 'status_display',
            'admin_note', 'reviewed_by', 'reviewed_by_name',
            'monthly_correction_count', 'max_free_corrections',
            'exceeds_monthly_limit', 'estimated_penalty', 'performance_warning',
            'created_at', 'updated_at',
        ]
        read_only_fields = [
            'employee', 'status', 'admin_note', 'reviewed_by',
            'monthly_correction_count', 'max_free_corrections',
            'exceeds_monthly_limit', 'estimated_penalty', 'performance_warning',
            'created_at', 'updated_at',
        ]

    def _get_obj_monthly_stats(self, obj):
        today = nepali_datetime.date.today()
        y, m = today.year, today.month
        req_date = getattr(obj, 'requested_date', None)
        if isinstance(req_date, nepali_datetime.date):
            y, m = req_date.year, req_date.month
        elif req_date:
            try:
                parts = str(req_date).strip().split('-')
                if len(parts) >= 2:
                    y, m = int(parts[0]), int(parts[1])
            except (TypeError, ValueError):
                pass
        return get_monthly_correction_stats(obj.employee, y, m)

    def get_monthly_correction_count(self, obj):
        return self._get_obj_monthly_stats(obj)["count"]

    def get_max_free_corrections(self, obj):
        return self._get_obj_monthly_stats(obj)["max_free"]

    def get_exceeds_monthly_limit(self, obj):
        return self._get_obj_monthly_stats(obj)["exceeds_limit"]

    def get_estimated_penalty(self, obj):
        return self._get_obj_monthly_stats(obj)["estimated_penalty"]

    def get_performance_warning(self, obj):
        stats = self._get_obj_monthly_stats(obj)
        if stats["exceeds_limit"]:
            return (
                f"Multiple attendance corrections ({stats['count']}/{stats['max_free']} free this month). "
                "Excessive corrections decrease performance score."
            )
        return None

    def get_employee_name(self, obj):
        if not obj.employee:
            return 'Employee'
        if obj.employee.user:
            name = getattr(obj.employee.user, 'full_name', '')
            if name and name.strip():
                return name.strip()
            first = obj.employee.user.first_name or ''
            last = obj.employee.user.last_name or ''
            full = f"{first} {last}".strip()
            if full:
                return full
            return obj.employee.user.email
        return f"Employee #{obj.employee.id}"

    def get_employee_email(self, obj):
        if obj.employee and obj.employee.user:
            return obj.employee.user.email
        return ''

    def get_reviewed_by_name(self, obj):
        if obj.reviewed_by:
            name = getattr(obj.reviewed_by, 'full_name', '')
            if name and name.strip():
                return name.strip()
            return obj.reviewed_by.email
        return None

    def validate_requested_date(self, value):
        if isinstance(value, nepali_datetime.date):
            parsed_date = value
        else:
            raw = str(value).strip()
            parts = raw.split('-')
            if len(parts) != 3:
                raise serializers.ValidationError('Invalid Nepali date format. Expected YYYY-MM-DD.')
            try:
                y, m, d = map(int, parts)
                parsed_date = nepali_datetime.date(y, m, d)
            except (TypeError, ValueError):
                raise serializers.ValidationError('Invalid Nepali date. Please provide a valid B.S. date (YYYY-MM-DD).')

        today = nepali_datetime.date.today()
        if parsed_date > today:
            raise serializers.ValidationError('Attendance correction cannot be requested for a future date.')

        return str(parsed_date)

    def validate(self, attrs):
        cin = attrs.get('requested_check_in')
        cout = attrs.get('requested_check_out')
        if cin and cout and cout < cin and cout.hour < 12 and cin.hour >= 8:
            import datetime as _dt
            attrs['requested_check_out'] = _dt.time(cout.hour + 12, cout.minute, cout.second)
        return attrs


def compute_overtime_clock_summary(employee, target_date, org_settings=None):
    """
    Computes live/actual attendance clock & Global Overtime Policy summary for
    (employee, target_date) so Admins reviewing an OvertimeRequest can immediately
    compare requested minutes against actual Check-In/Out and policy eligibility.
    """
    from attendance.schedule_utils import compute_overtime_minutes
    from organization.models import OrganizationSettings

    if org_settings is None and employee is not None:
        org = getattr(employee, 'organization', None)
        if org:
            org_settings = OrganizationSettings.objects.filter(organization=org).first()

    att = Attendance.objects.filter(
        employee=employee,
        date=target_date,
    ).prefetch_related('check_ins_outs').first()

    if not att:
        return {
            'has_attendance': False,
            'has_checked_out': False,
            'check_in_time': None,
            'check_out_time': None,
            'worked_hours': 0.0,
            'break_minutes': 0,
            'policy_eligible_minutes': 0,
            'policy_warning': 'No check-in recorded yet (pre-approval or absent).',
        }

    cios = sorted(list(att.check_ins_outs.all()), key=lambda c: c.id)
    first_ci = next((c.check_in for c in cios if c.check_in), None)
    last_co = next((c.check_out for c in reversed(cios) if c.check_out), None)
    has_open = any(c.check_in and not c.check_out for c in cios)
    worked_secs = att.total_working_hours[1]
    worked_hours = round(worked_secs / 3600.0, 2)

    break_mins = sum(
        int(act.duration_minutes or 0)
        for act in WorkActivityLog.objects.filter(
            employee=employee,
            date=target_date,
            is_break=True,
        )
    )

    policy_eligible = 0
    warning = None
    if not first_ci:
        warning = 'No check-in recorded yet.'
    elif not last_co:
        warning = 'Currently clocked in (not checked out yet — pre-approval caps final OT on checkout).'
    elif org_settings and org_settings.check_out_time:
        approved_late = LateArrivalRequest.objects.filter(
            employee=employee,
            requested_date=target_date,
            status='approved',
        ).first()
        policy_eligible = compute_overtime_minutes(
            last_co,
            org_settings.check_out_time,
            org_settings.overtime_grace_minutes,
            first_check_in=first_ci,
            scheduled_check_in=org_settings.check_in_time,
            total_worked_seconds=worked_secs,
            break_minutes=break_mins,
            org_settings=org_settings,
            approved_late_arrival_time=approved_late.expected_arrival_time if approved_late else None,
        )
        if policy_eligible == 0:
            warning = '0m policy-eligible under Global Overtime Policy (late check-in, incomplete shift, or within grace).'
        elif has_open:
            warning = 'Employee still has an open session today.'

    return {
        'has_attendance': True,
        'has_checked_out': bool(last_co and not has_open),
        'check_in_time': str(first_ci) if first_ci else None,
        'check_out_time': str(last_co) if last_co else None,
        'worked_hours': worked_hours,
        'break_minutes': break_mins,
        'policy_eligible_minutes': int(policy_eligible),
        'policy_warning': warning,
    }


class OvertimeRequestSerializer(serializers.ModelSerializer):
    employee_name = serializers.SerializerMethodField()
    employee_email = serializers.SerializerMethodField()
    employee_id = serializers.IntegerField(source='employee.id', read_only=True)
    status_display = serializers.CharField(source='get_status_display', read_only=True)
    reviewed_by_name = serializers.SerializerMethodField()
    requested_date = serializers.CharField()
    requested_label = serializers.SerializerMethodField()
    approved_label = serializers.SerializerMethodField()
    actual_eligible_label = serializers.SerializerMethodField()
    clock_summary = serializers.SerializerMethodField()

    class Meta:
        model = OvertimeRequest
        fields = [
            'id',
            'employee_id',
            'employee_name',
            'employee_email',
            'requested_date',
            'requested_minutes',
            'requested_label',
            'approved_minutes',
            'approved_label',
            'actual_eligible_minutes',
            'actual_eligible_label',
            'reason',
            'status',
            'status_display',
            'admin_note',
            'reviewed_by_name',
            'clock_summary',
            'created_at',
            'updated_at',
        ]
        read_only_fields = [
            'id',
            'employee_id',
            'employee_name',
            'employee_email',
            'approved_minutes',
            'actual_eligible_minutes',
            'status',
            'status_display',
            'admin_note',
            'reviewed_by_name',
            'clock_summary',
            'created_at',
            'updated_at',
        ]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        data['requested_date'] = str(instance.requested_date) if instance.requested_date else None
        return data

    def get_employee_name(self, obj):
        if obj.employee and obj.employee.user:
            name = getattr(obj.employee.user, 'full_name', '')
            if name and name.strip():
                return name.strip()
            first = obj.employee.user.first_name or ''
            last = obj.employee.user.last_name or ''
            full = f"{first} {last}".strip()
            return full if full else obj.employee.user.email
        return f"Employee #{obj.employee_id}"

    def get_employee_email(self, obj):
        if obj.employee and obj.employee.user:
            return obj.employee.user.email
        return ''

    def get_reviewed_by_name(self, obj):
        if obj.reviewed_by:
            name = getattr(obj.reviewed_by, 'full_name', '')
            if name and name.strip():
                return name.strip()
            return obj.reviewed_by.email
        return None

    def get_requested_label(self, obj):
        from attendance.schedule_utils import format_overtime_label
        return format_overtime_label(obj.requested_minutes)

    def get_approved_label(self, obj):
        from attendance.schedule_utils import format_overtime_label
        return format_overtime_label(obj.approved_minutes or 0)

    def get_actual_eligible_label(self, obj):
        from attendance.schedule_utils import format_overtime_label
        return format_overtime_label(obj.actual_eligible_minutes or 0)

    def get_clock_summary(self, obj):
        org_settings_map = self.context.get('org_settings_map') or {}
        org_settings = org_settings_map.get(obj.organization_id)
        return compute_overtime_clock_summary(
            obj.employee, obj.requested_date, org_settings=org_settings
        )

    def validate_requested_date(self, value):
        import datetime as _py_dt

        parsed_date = _parse_bs_date_str(value, 'Overtime Date')
        today_bs = nepali_datetime.datetime.now().date()
        min_allowed_ad = today_bs.to_datetime_date() - _py_dt.timedelta(days=7)
        if parsed_date.to_datetime_date() < min_allowed_ad:
            raise serializers.ValidationError(
                'Post-shift overtime claims can only be submitted within the last 7 days.'
            )
        return parsed_date

    def validate_requested_minutes(self, value):
        if value is None or int(value) < 1:
            raise serializers.ValidationError('Requested overtime must be at least 1 minute.')
        if int(value) > 720:
            raise serializers.ValidationError('Requested overtime cannot exceed 720 minutes (12 hours) per day.')
        return int(value)

    def validate_reason(self, value):
        if not value or not str(value).strip():
            raise serializers.ValidationError('Please provide a reason for the overtime request.')
        return str(value).strip()


def compute_late_arrival_summary(employee, target_date, expected_arrival_time, org_settings=None):
    """
    Compares an employee's requested expected_arrival_time against their actual
    Check-In time on target_date so Admins reviewing a LateArrivalRequest have full context.
    """
    import datetime as _py_dt
    from attendance.schedule_utils import format_time_12h
    from organization.models import OrganizationSettings

    if org_settings is None and employee is not None:
        org = getattr(employee, 'organization', None)
        if org:
            org_settings = OrganizationSettings.objects.filter(organization=org).first()

    att = Attendance.objects.filter(
        employee=employee,
        date=target_date,
    ).prefetch_related('check_ins_outs').first()

    first_ci = None
    if att:
        cios = sorted(list(att.check_ins_outs.all()), key=lambda c: c.id)
        first_ci = next((c.check_in for c in cios if c.check_in), None)

    sched_in = getattr(org_settings, 'check_in_time', None) if org_settings else None
    base = _py_dt.date(2000, 1, 1)

    mins_after_shift = 0
    if expected_arrival_time and sched_in:
        diff = int((
            _py_dt.datetime.combine(base, expected_arrival_time)
            - _py_dt.datetime.combine(base, sched_in)
        ).total_seconds() // 60)
        mins_after_shift = max(0, diff)

    if not first_ci:
        return {
            'has_checked_in': False,
            'actual_check_in_time': None,
            'arrived_within_expected': None,
            'minutes_after_shift_start': mins_after_shift,
            'comparison_note': 'Not checked in yet (advance notice).',
        }

    ci_dt = _py_dt.datetime.combine(base, first_ci)
    exp_dt = _py_dt.datetime.combine(base, expected_arrival_time) if expected_arrival_time else None
    if exp_dt is not None:
        diff_from_expected = int((ci_dt - exp_dt).total_seconds() // 60)
        within = diff_from_expected <= 0
        if within:
            note = f'Checked in at {format_time_12h(first_ci)} (within expected {format_time_12h(expected_arrival_time)}).'
        else:
            note = f'Checked in at {format_time_12h(first_ci)} ({diff_from_expected}m after expected {format_time_12h(expected_arrival_time)}).'
    else:
        within = None
        note = f'Checked in at {format_time_12h(first_ci)}.'

    return {
        'has_checked_in': True,
        'actual_check_in_time': str(first_ci),
        'arrived_within_expected': within,
        'minutes_after_shift_start': mins_after_shift,
        'comparison_note': note,
    }


class LateArrivalRequestSerializer(serializers.ModelSerializer):
    employee_name = serializers.SerializerMethodField()
    employee_email = serializers.SerializerMethodField()
    employee_id = serializers.IntegerField(source='employee.id', read_only=True)
    status_display = serializers.CharField(source='get_status_display', read_only=True)
    reviewed_by_name = serializers.SerializerMethodField()
    requested_date = serializers.CharField()
    arrival_summary = serializers.SerializerMethodField()

    class Meta:
        model = LateArrivalRequest
        fields = [
            'id',
            'employee_id',
            'employee_name',
            'employee_email',
            'requested_date',
            'expected_arrival_time',
            'reason',
            'status',
            'status_display',
            'admin_note',
            'reviewed_by_name',
            'arrival_summary',
            'created_at',
            'updated_at',
        ]
        read_only_fields = [
            'id',
            'employee_id',
            'employee_name',
            'employee_email',
            'status',
            'status_display',
            'admin_note',
            'reviewed_by_name',
            'arrival_summary',
            'created_at',
            'updated_at',
        ]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        data['requested_date'] = str(instance.requested_date) if instance.requested_date else None
        return data

    def get_employee_name(self, obj):
        if obj.employee and obj.employee.user:
            name = getattr(obj.employee.user, 'full_name', '')
            if name and name.strip():
                return name.strip()
            first = obj.employee.user.first_name or ''
            last = obj.employee.user.last_name or ''
            full = f"{first} {last}".strip()
            return full if full else obj.employee.user.email
        return f"Employee #{obj.employee_id}"

    def get_employee_email(self, obj):
        if obj.employee and obj.employee.user:
            return obj.employee.user.email
        return ''

    def get_reviewed_by_name(self, obj):
        if obj.reviewed_by:
            name = getattr(obj.reviewed_by, 'full_name', '')
            if name and name.strip():
                return name.strip()
            return obj.reviewed_by.email
        return None

    def get_arrival_summary(self, obj):
        org_settings_map = self.context.get('org_settings_map') or {}
        org_settings = org_settings_map.get(obj.organization_id)
        return compute_late_arrival_summary(
            obj.employee,
            obj.requested_date,
            obj.expected_arrival_time,
            org_settings=org_settings,
        )

    def validate_requested_date(self, value):
        import datetime as _py_dt

        parsed_date = _parse_bs_date_str(value, 'Late Arrival Date')
        today_bs = nepali_datetime.datetime.now().date()
        min_allowed_ad = today_bs.to_datetime_date() - _py_dt.timedelta(days=3)
        if parsed_date.to_datetime_date() < min_allowed_ad:
            raise serializers.ValidationError(
                'Late arrival requests can only be submitted for today, upcoming dates, or up to 3 days back.'
            )
        return parsed_date

    def validate_reason(self, value):
        if not value or not str(value).strip():
            raise serializers.ValidationError('Please provide a reason for arriving late.')
        return str(value).strip()


