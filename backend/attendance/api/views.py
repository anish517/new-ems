import nepali_datetime
from rest_framework import status, generics
from rest_framework.response import Response
from rest_framework.views import APIView
from rest_framework.permissions import IsAuthenticated, BasePermission, AllowAny
from django.http import HttpResponse
import csv

from attendance.models import (
    Attendance,
    CheckInOut,
    RemoteWorkPermission,
    RemoteWorkRequest,
    AttendanceCorrectionRequest,
    OvertimeRequest,
    LateArrivalRequest,
    WorkActivityLog,
)
from attendance.utils import is_within_radius
from attendance.schedule_utils import (
    close_open_activities_for_employee,
    compute_overtime_minutes,
    format_overtime_label,
    format_time_12h,
    is_within_check_in_window,
    serialize_work_activity,
    summarize_activities_for_day,
    sync_auto_checkout_for_employee,
    sync_auto_checkout_for_org,
)
from organization.models import Employee, OrganizationAddress, OrganizationSettings
from .serializers import (
    AttendanceSerializer,
    RemoteWorkPermissionSerializer,
    RemoteWorkRequestSerializer,
    AttendanceCorrectionRequestSerializer,
    OvertimeRequestSerializer,
    LateArrivalRequestSerializer,
    compute_overtime_clock_summary,
    compute_late_arrival_summary,
    get_monthly_correction_stats,
)
from rest_framework_simplejwt.tokens import AccessToken
from rest_framework_simplejwt.exceptions import TokenError, InvalidToken
from django.contrib.auth import get_user_model


class IsOrgAdmin(BasePermission):
    """Allows access only to org admins (users whose employee.canManage is true)."""
    def has_permission(self, request, view):
        try:
            # Super admins (linked via organization FK) are also admins
            return bool(request.user.organization.exists() or request.user.is_superuser)
        except Exception:
            return False


def is_admin_user(user):
    """Returns True if the user has administrative/managerial privileges."""
    try:
        if user.is_superuser or user.organization.exists():
            return True
        if hasattr(user, 'employee'):
            emp = user.employee
            if getattr(emp, 'canManage', False):
                return True
            if emp.organization and user in emp.organization.admin_users.all():
                return True
        return False
    except Exception:
        return False


class AttendanceDetailAPIView(generics.RetrieveUpdateDestroyAPIView):
    permission_classes = [IsAuthenticated]
    queryset = Attendance.objects.all()
    serializer_class = AttendanceSerializer


class RetrieveTotalWorkingHourAPIView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, employee_id, format=None):
        try:
            employee = Employee.objects.get(id=employee_id)
        except Employee.DoesNotExist:
            return Response({'message': 'Employee not found'}, status=status.HTTP_404_NOT_FOUND)

        selected_year = request.GET.get('nepali_year') or request.GET.get('selected_year')
        selected_month = request.GET.get('nepali_month') or request.GET.get('selected_month')
        start_date_str = request.GET.get('start_date')
        end_date_str = request.GET.get('end_date')

        all_attendance = Attendance.objects.filter(
            organization=employee.organization, 
            employee=employee
        ).prefetch_related('check_ins_outs')

        if start_date_str and end_date_str:
            try:
                sy, sm, sd = map(int, start_date_str.split('-'))
                ey, em, ed = map(int, end_date_str.split('-'))
                s_nepali = nepali_datetime.date(sy, sm, sd)
                e_nepali = nepali_datetime.date(ey, em, ed)
                monthly_attendance = [a for a in all_attendance if a.date >= s_nepali and a.date <= e_nepali]
                
                # Calculate working days in range
                working_days = 0
                curr = s_nepali
                while curr <= e_nepali:
                    py_date = curr.to_datetime_date()
                    if py_date.isoweekday() != 6: # 6 = Saturday
                        working_days += 1
                    try:
                        curr = curr + nepali_datetime.timedelta(days=1)
                    except Exception:
                        break # Simplistic fallback
                
                total_no_of_days_present = len([a for a in monthly_attendance if a.has_checked_in()])
            except Exception:
                monthly_attendance = []
                working_days = 0
                total_no_of_days_present = 0
        else:
            current_month = nepali_datetime.date.today().month
            current_year = nepali_datetime.date.today().year
            y = int(selected_year) if selected_year else current_year
            m = int(selected_month) if selected_month else current_month
            monthly_attendance = [a for a in all_attendance if getattr(a.date, 'year', None) == y and getattr(a.date, 'month', None) == m]
            total_no_of_days_present = Attendance.get_no_of_present_days(employee=employee, year=y, month=m)
            
            # Count Saturdays in the selected Nepali month
            from calendar_app.utilities import total_days_in_month as nepali_total_days
            days_in_month = nepali_total_days(year=y, month=m)
            working_days = 0
            for day in range(1, days_in_month + 1):
                try:
                    nep_date = nepali_datetime.date(y, m, day)
                    py_date = nep_date.to_datetime_date()
                    if py_date.isoweekday() != 6:  # 6 = Saturday
                        working_days += 1
                except Exception:
                    pass

        current_month_total_working_hour = 0
        for attendance in monthly_attendance:
            _, total_working_seconds = attendance.total_working_hours
            current_month_total_working_hour += total_working_seconds / 3600
            
        # Calculate expected monthly working hours dynamically from OrganizationSettings shift first
        try:
            import datetime as _dt
            org = employee.organization
            org_settings = OrganizationSettings.objects.filter(organization=org).first() if org else None
            if (
                org_settings
                and org_settings.check_in_time
                and org_settings.check_out_time
                and org_settings.check_out_time > org_settings.check_in_time
            ):
                open_dt = _dt.datetime.combine(_dt.date.today(), org_settings.check_in_time)
                close_dt = _dt.datetime.combine(_dt.date.today(), org_settings.check_out_time)
                shift_hours = (close_dt - open_dt).total_seconds() / 3600
            elif org and org.opening_time and org.closing_time:
                open_dt = _dt.datetime.combine(_dt.date.today(), org.opening_time)
                close_dt = _dt.datetime.combine(_dt.date.today(), org.closing_time)
                shift_hours = (close_dt - open_dt).total_seconds() / 3600
            else:
                shift_hours = 8.0  # default 8-hour day

            expected_monthly_hours = round(shift_hours * working_days, 2)
        except Exception:
            expected_monthly_hours = 182  # safe fallback

        return Response({
            'total_working_hour': round(current_month_total_working_hour, 2),
            'remaining_working_hour': round(expected_monthly_hours - current_month_total_working_hour, 2),
            'total_no_of_days_present': total_no_of_days_present,
        }, status=status.HTTP_200_OK)


class EmployeeAttendanceAPIView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, employee_id, format=None):
        try:
            employee = Employee.objects.get(id=employee_id)
        except Employee.DoesNotExist:
            return Response({'message': 'Employee not found'}, status=status.HTTP_404_NOT_FOUND)

        current_year = nepali_datetime.date.today().year
        yearly_attendance_history = [0] * 12

        for attendance in Attendance.objects.filter(employee=employee):
            if attendance.date.year == current_year and attendance.has_checked_in():
                yearly_attendance_history[attendance.date.month - 1] += 1

        total_days_in_year = sum(yearly_attendance_history)
        working_days_in_year = nepali_datetime.date.today().timetuple().tm_yday
        shift_completion_percentage = (
            total_days_in_year / working_days_in_year) * 100 if working_days_in_year else 0

        return Response({
            'id': employee.id,
            'first_name': employee.user.first_name,
            'last_name': employee.user.last_name,
            'email': employee.user.email,
            'percentage_shift_completion': round(shift_completion_percentage, 2),
            'yearly_attendance_history': yearly_attendance_history,
        }, status=status.HTTP_200_OK)


class CheckIn(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        # Admin restriction: Admins cannot clock in (employee-only action)
        if is_admin_user(request.user):
            return Response({"error": "Attendance clock-in is reserved for employee staff members only."},
                            status=status.HTTP_403_FORBIDDEN)

        user_lat = request.data.get("latitude")
        user_lng = request.data.get("longitude")

        if user_lat is None or user_lng is None:
            return Response({"error": "Latitude and longitude are required."},
                            status=status.HTTP_400_BAD_REQUEST)

        try:
            user_lat = float(user_lat)
            user_lng = float(user_lng)
        except (ValueError, TypeError):
            return Response({"error": "Latitude and longitude must be valid numbers."},
                            status=status.HTTP_400_BAD_REQUEST)

        try:
            organization = request.user.employee.organization
        except Exception:
            return Response({"error": "No employee profile linked to this account."},
                            status=status.HTTP_400_BAD_REQUEST)

        # ── Load Global Settings (master switches + geolocation + schedule) ───
        now_np = nepali_datetime.datetime.now()
        org_settings = OrganizationSettings.objects.filter(organization=organization).first()
        sync_auto_checkout_for_employee(
            request.user.employee, org_settings=org_settings, now_np=now_np
        )

        # Enforce configured shift check-in time window (applies to both In-Office & WFH)
        within_window, window_error = is_within_check_in_window(now_np.time(), org_settings)
        if not within_window:
            return Response({'error': window_error}, status=status.HTTP_403_FORBIDDEN)

        enable_in_office = org_settings.enable_in_office_attendance if org_settings else True
        enable_remote = org_settings.enable_remote_attendance if org_settings else True
        allowed_radius = (org_settings.allowed_attendance_radius or 100) if org_settings else 100

        # Use settings lat/lng if configured, else fall back to OrganizationAddress
        office_lat = (org_settings.office_latitude if org_settings and org_settings.office_latitude is not None else None)
        office_lng = (org_settings.office_longitude if org_settings and org_settings.office_longitude is not None else None)

        if office_lat is None or office_lng is None:
            organization_address = OrganizationAddress.objects.filter(
                organization=organization, primary=True).first()
            if organization_address is None:
                return Response({"error": "Organization geolocation not configured. Set it in Accounts → Global Settings."},
                                status=status.HTTP_400_BAD_REQUEST)
            office_lat = organization_address.latitude
            office_lng = organization_address.longitude

        # ── Check remote work permission (individual) ─────────────────────────
        remote_work_permission = RemoteWorkPermission.objects.filter(
            employee=request.user.employee
        ).first()
        remote_status = (
            remote_work_permission.get_status(today=now_np.date())
            if remote_work_permission
            else 'inactive'
        )

        # ── Compute whether within office radius ──────────────────────────────
        within_organization_radius = is_within_radius(
            current_lat=user_lat, current_lng=user_lng,
            target_lat=office_lat,
            target_lng=office_lng,
            radius_meters=allowed_radius)

        # ── Apply master switches ─────────────────────────────────────────────
        # Case 1: Employee is in office range but in-office attendance is disabled
        if within_organization_radius and not enable_in_office:
            return Response(
                {'error': 'In-office attendance is currently disabled by your admin.'},
                status=status.HTTP_403_FORBIDDEN)

        # Case 2: Employee is outside office range
        if not within_organization_radius:
            # Global remote toggle is master switch — overrides individual permissions
            if not enable_remote:
                return Response(
                    {'error': 'Remote attendance is currently disabled by your admin.'},
                    status=status.HTTP_403_FORBIDDEN)
            # Global remote is on — check individual permission status & window
            if remote_status == 'scheduled' and remote_work_permission:
                return Response(
                    {
                        'error': (
                            f'Your remote work approval is scheduled for '
                            f'{remote_work_permission.from_date} to {remote_work_permission.to_date} '
                            f'and is not active today.'
                        )
                    },
                    status=status.HTTP_403_FORBIDDEN)
            if remote_status == 'expired' and remote_work_permission:
                return Response(
                    {
                        'error': (
                            f'Your remote work permission expired on '
                            f'{remote_work_permission.to_date} and has been automatically revoked.'
                        )
                    },
                    status=status.HTTP_403_FORBIDDEN)
            if remote_status != 'active' or not remote_work_permission:
                return Response(
                    {'error': 'You are not within the office radius. Contact your admin to enable remote work.'},
                    status=status.HTTP_403_FORBIDDEN)
            if not remote_work_permission.has_perm(user_lat, user_lng, today=now_np.date()):
                return Response(
                    {'error': 'You are not within the approved 50m radius of your remote work location.'},
                    status=status.HTTP_403_FORBIDDEN)

        photo = request.FILES.get('photo')

        try:
            check_in = Attendance.check_in(
                request.user.employee, lat=user_lat, lng=user_lng,
                within_radius=within_organization_radius, photo=photo, now_np=now_np)
        except ValueError as e:
            return Response({'error': str(e)}, status=status.HTTP_409_CONFLICT)

        return Response({
            "check_in_time": check_in.check_in,
            "is_remote": check_in.attendance.is_remote,
        })


class CheckOut(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        # Admin restriction: Admins cannot clock out (employee-only action)
        if is_admin_user(request.user):
            return Response({"error": "Attendance clock-out is reserved for employee staff members only."},
                            status=status.HTTP_403_FORBIDDEN)

        user_lat = request.data.get("latitude")
        user_lng = request.data.get("longitude")

        if user_lat is None or user_lng is None:
            return Response({"error": "Latitude and longitude are required."},
                            status=status.HTTP_400_BAD_REQUEST)

        try:
            user_lat = float(user_lat)
            user_lng = float(user_lng)
        except (ValueError, TypeError):
            return Response({"error": "Latitude and longitude must be valid numbers."},
                            status=status.HTTP_400_BAD_REQUEST)

        try:
            organization = request.user.employee.organization
        except Exception:
            return Response({"error": "No employee profile linked to this account."},
                            status=status.HTTP_400_BAD_REQUEST)

        # ── Load Global Settings (master switches + geolocation + schedule) ───
        now_np = nepali_datetime.datetime.now()
        org_settings = OrganizationSettings.objects.filter(organization=organization).first()

        enable_remote = org_settings.enable_remote_attendance if org_settings else True
        allowed_radius = (org_settings.allowed_attendance_radius or 100) if org_settings else 100

        office_lat = (org_settings.office_latitude if org_settings and org_settings.office_latitude is not None else None)
        office_lng = (org_settings.office_longitude if org_settings and org_settings.office_longitude is not None else None)

        if office_lat is None or office_lng is None:
            organization_address = OrganizationAddress.objects.filter(
                organization=organization, primary=True).first()
            if organization_address is None:
                return Response({"error": "Organization geolocation not configured. Set it in Accounts → Global Settings."},
                                status=status.HTTP_400_BAD_REQUEST)
            office_lat = organization_address.latitude
            office_lng = organization_address.longitude

        # ── Check remote work permission (individual) ─────────────────────────
        remote_work_permission = RemoteWorkPermission.objects.filter(
            employee=request.user.employee
        ).first()
        remote_status = (
            remote_work_permission.get_status(today=now_np.date())
            if remote_work_permission
            else 'inactive'
        )

        within_organization_radius = is_within_radius(
            current_lat=user_lat, current_lng=user_lng,
            target_lat=office_lat,
            target_lng=office_lng,
            radius_meters=allowed_radius)

        if not within_organization_radius:
            if not enable_remote:
                return Response(
                    {'error': 'Remote attendance is currently disabled by your admin.'},
                    status=status.HTTP_403_FORBIDDEN)
            if remote_status == 'scheduled' and remote_work_permission:
                return Response(
                    {
                        'error': (
                            f'Your remote work approval is scheduled for '
                            f'{remote_work_permission.from_date} to {remote_work_permission.to_date} '
                            f'and is not active today.'
                        )
                    },
                    status=status.HTTP_403_FORBIDDEN)
            if remote_status == 'expired' and remote_work_permission:
                return Response(
                    {
                        'error': (
                            f'Your remote work permission expired on '
                            f'{remote_work_permission.to_date} and has been automatically revoked.'
                        )
                    },
                    status=status.HTTP_403_FORBIDDEN)
            if remote_status != 'active' or not remote_work_permission:
                return Response(
                    {'error': 'You are not within the office radius. Contact your admin to enable remote work.'},
                    status=status.HTTP_403_FORBIDDEN)
            if not remote_work_permission.has_perm(user_lat, user_lng, today=now_np.date()):
                return Response(
                    {'error': 'You are not within the approved 50m radius of your remote work location.'},
                    status=status.HTTP_403_FORBIDDEN)

        photo = request.FILES.get('photo')

        try:
            check_in = Attendance.check_out(
                request.user.employee, lat=user_lat, lng=user_lng,
                within_radius=within_organization_radius, photo=photo, now_np=now_np)
        except ValueError as e:
            return Response({'error': str(e)}, status=status.HTTP_400_BAD_REQUEST)

        # Auto-close any open break/activity so timers never leak past check-out
        close_open_activities_for_employee(
            request.user.employee, now_np.date(), check_in.check_out, auto_closed=True
        )

        # Mark foreground geofenced auto check-out & compute overtime (applies in both Auto and Manual modes)
        raw_is_auto = request.data.get('is_auto', False)
        is_auto_flag = (
            raw_is_auto is True
            or str(raw_is_auto).strip().lower() in ('1', 'true', 'yes')
        )
        updated_fields = []
        if is_auto_flag and org_settings and org_settings.checkout_mode == 'auto':
            check_in.is_auto_checked_out = True
            updated_fields.append('is_auto_checked_out')

        ot_mins = 0
        has_active_ot_req = False
        if org_settings and org_settings.check_out_time:
            att = check_in.attendance
            day_checkins = list(att.check_ins_outs.all().order_by('id'))
            first_ci = next((c.check_in for c in day_checkins if c.check_in), check_in.check_in)
            day_worked_secs = att.total_working_hours[1]
            day_break_mins = sum(
                int(act.duration_minutes or 0)
                for act in WorkActivityLog.objects.filter(
                    employee=request.user.employee,
                    date=att.date,
                    is_break=True,
                )
            )
            approved_late_time = _get_approved_late_arrival_time(
                request.user.employee, att.date
            )
            ot_mins = compute_overtime_minutes(
                check_in.check_out,
                org_settings.check_out_time,
                org_settings.overtime_grace_minutes,
                first_check_in=first_ci,
                scheduled_check_in=org_settings.check_in_time,
                total_worked_seconds=day_worked_secs,
                break_minutes=day_break_mins,
                org_settings=org_settings,
                approved_late_arrival_time=approved_late_time,
            )
            # Keep any existing pending/approved OvertimeRequest snapshot synced with actual clock OT
            active_ot_qs = OvertimeRequest.objects.filter(
                employee=request.user.employee,
                requested_date=att.date,
                status__in=['pending', 'approved'],
            )
            has_active_ot_req = active_ot_qs.exists()
            if has_active_ot_req:
                active_ot_qs.update(actual_eligible_minutes=ot_mins)

            credited_ot = _resolve_approved_overtime(
                request.user.employee, att.date, ot_mins, org_settings
            )
            if credited_ot > 0:
                check_in.overtime_minutes = credited_ot
                updated_fields.append('overtime_minutes')

        if updated_fields:
            check_in.save(update_fields=updated_fields)

        require_ot_approval = bool(getattr(org_settings, 'require_overtime_approval', True)) if org_settings else True
        can_request_ot = bool(
            ot_mins > 0
            and check_in.overtime_minutes == 0
            and not has_active_ot_req
            and org_settings
            and getattr(org_settings, 'overtime_enabled', True)
            and require_ot_approval
        )

        return Response({
            "check_out_time": check_in.check_out,
            "is_remote": check_in.attendance.is_remote,
            "overtime_minutes": check_in.overtime_minutes,
            "is_overtime": check_in.overtime_minutes > 0,
            "overtime_label": format_overtime_label(check_in.overtime_minutes),
            "eligible_overtime_minutes": int(ot_mins),
            "require_overtime_approval": require_ot_approval,
            "can_request_overtime": can_request_ot,
            "is_auto_checked_out": check_in.is_auto_checked_out,
        })


def _get_approved_late_arrival_time(employee, target_date):
    """Returns expected_arrival_time if employee has an Admin-approved LateArrivalRequest for target_date."""
    req = LateArrivalRequest.objects.filter(
        employee=employee,
        requested_date=target_date,
        status='approved',
    ).first()
    return req.expected_arrival_time if req else None


def _resolve_approved_overtime(employee, target_date, policy_ot_minutes, org_settings, approved_override=None):
    """
    Enforces OrganizationSettings.require_overtime_approval:
    - When False: returns policy_ot_minutes directly (auto-credit).
    - When True: checks for an approved OvertimeRequest for (employee, target_date)
      and caps credited overtime at min(approved_minutes, policy_ot_minutes).
      Returns 0 if no approved request exists so unapproved OT never shows on UI/CSV.
    """
    if not policy_ot_minutes or policy_ot_minutes <= 0:
        return 0
    require_approval = bool(getattr(org_settings, 'require_overtime_approval', True)) if org_settings else True
    if not require_approval:
        return int(policy_ot_minutes)
    if approved_override is not None:
        approved_mins = int(approved_override or 0)
    else:
        approved_req = OvertimeRequest.objects.filter(
            employee=employee,
            requested_date=target_date,
            status='approved',
        ).first()
        approved_mins = int(approved_req.approved_minutes or 0) if approved_req else 0
    if approved_mins <= 0:
        return 0
    return min(approved_mins, int(policy_ot_minutes))


def _compute_session_seconds(checkins_sorted, att_date, today_bs, now_time):
    """
    Computes exact closed-session seconds, open-session status, and cumulative
    live elapsed seconds for today's active session without affecting stored
    closed-session totals used for payroll/reports.
    """
    import datetime as _py_dt

    base_day = _py_dt.date(2000, 1, 1)
    completed_seconds = 0
    open_checkin = None
    for ci in checkins_sorted:
        if ci.check_in and ci.check_out:
            cin = _py_dt.datetime.combine(base_day, ci.check_in)
            cout = _py_dt.datetime.combine(base_day, ci.check_out)
            if cout < cin:
                cout += _py_dt.timedelta(days=1)
            completed_seconds += int((cout - cin).total_seconds())
        elif ci.check_in and not ci.check_out:
            open_checkin = ci

    has_open_session = open_checkin is not None
    is_active_today = bool(has_open_session and att_date == today_bs)
    live_elapsed_seconds = completed_seconds
    if is_active_today and open_checkin and open_checkin.check_in:
        cin = _py_dt.datetime.combine(base_day, open_checkin.check_in)
        now_dt = _py_dt.datetime.combine(base_day, now_time)
        elapsed_active = int((now_dt - cin).total_seconds())
        if elapsed_active > 0:
            live_elapsed_seconds += elapsed_active

    return {
        'completed_seconds': completed_seconds,
        'has_open_session': has_open_session,
        'is_active_today': is_active_today,
        'live_elapsed_seconds': live_elapsed_seconds,
        'open_checkin': open_checkin,
    }


class TodayAttendanceStatusAPIView(APIView):
    """Returns today's check-in status for the current employee."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        now_np = nepali_datetime.datetime.now()
        today = now_np.date()

        schedule_meta = {
            'checkout_mode': 'auto',
            'enforce_check_in_window': False,
            'check_in_time_window': None,
            'check_out_time_window': None,
            'overtime_enabled': True,
            'overtime_policy_mode': 'strict_checkin_and_shift',
            'overtime_checkin_grace_minutes': 10,
            'overtime_grace_minutes': 10,
            'deduct_breaks_from_overtime': False,
            'require_overtime_approval': True,
            'eligible_overtime_minutes_today': 0,
            'is_within_check_in_window': True,
            'check_in_window_message': None,
            'is_auto_checked_out_today': False,
            'overtime_minutes_today': 0,
            'is_overtime_today': False,
            'overtime_label_today': '',
            'active_activity': None,
            'today_break_minutes': 0,
            'today_work_activity_minutes': 0,
            'max_daily_break_minutes': 60,
            'is_high_break_today': False,
            'today_activities': [],
        }
        empty_payload = {
            'is_checked_in': False,
            'check_in_time': None,
            'first_check_in_time': None,
            'has_checked_out_today': False,
            'sessions_count': 0,
            'completed_seconds_today': 0,
            'elapsed_seconds_today': 0,
            **schedule_meta,
        }
        try:
            employee = request.user.employee
        except Exception:
            return Response(empty_payload)

        org = getattr(employee, 'organization', None)
        org_settings = OrganizationSettings.objects.filter(organization=org).first() if org else None
        sync_auto_checkout_for_employee(employee, org_settings=org_settings, now_np=now_np)

        max_daily_break = 60
        if org_settings:
            within_window, window_err = is_within_check_in_window(now_np.time(), org_settings)
            max_daily_break = int(
                org_settings.max_daily_break_minutes
                if org_settings.max_daily_break_minutes is not None
                else 60
            )
            schedule_meta.update({
                'checkout_mode': org_settings.checkout_mode or 'auto',
                'enforce_check_in_window': bool(org_settings.enforce_check_in_window),
                'check_in_time_window': str(org_settings.check_in_time) if org_settings.check_in_time else None,
                'check_out_time_window': str(org_settings.check_out_time) if org_settings.check_out_time else None,
                'overtime_enabled': bool(getattr(org_settings, 'overtime_enabled', True)),
                'overtime_policy_mode': getattr(org_settings, 'overtime_policy_mode', 'strict_checkin_and_shift') or 'strict_checkin_and_shift',
                'overtime_checkin_grace_minutes': int(org_settings.overtime_checkin_grace_minutes if getattr(org_settings, 'overtime_checkin_grace_minutes', None) is not None else 10),
                'overtime_grace_minutes': int(org_settings.overtime_grace_minutes if org_settings.overtime_grace_minutes is not None else 10),
                'deduct_breaks_from_overtime': bool(getattr(org_settings, 'deduct_breaks_from_overtime', False)),
                'require_overtime_approval': bool(getattr(org_settings, 'require_overtime_approval', True)),
                'max_daily_break_minutes': max_daily_break,
                'is_within_check_in_window': within_window,
                'check_in_window_message': window_err,
            })

        # Independent daily break & work activity summary (read-only alongside attendance)
        today_acts = list(
            WorkActivityLog.objects.filter(employee=employee, date=today).select_related('employee__user')
        )
        act_summary = summarize_activities_for_day(
            today_acts,
            is_today=True,
            now_time=now_np.time(),
            max_daily_break_minutes=max_daily_break,
        )
        schedule_meta.update({
            'active_activity': act_summary['active_activity'],
            'today_break_minutes': act_summary['break_minutes'],
            'today_work_activity_minutes': act_summary['work_activity_minutes'],
            'is_high_break_today': act_summary['is_high_break'],
            'today_activities': act_summary['activities'],
        })

        attendance = Attendance.objects.filter(
            employee=employee, date=today
        ).prefetch_related('check_ins_outs').first()
        if not attendance:
            return Response({**empty_payload, **schedule_meta})

        checkins_sorted = sorted(attendance.check_ins_outs.all(), key=lambda x: x.id)
        timing = _compute_session_seconds(checkins_sorted, attendance.date, today, now_np.time())
        open_checkin = timing['open_checkin']
        first_checkin = next((c for c in checkins_sorted if c.check_in), None)
        has_checked_out_today = any(c.check_out is not None for c in checkins_sorted)
        is_auto_checked_out_today = any(bool(c.is_auto_checked_out) for c in checkins_sorted)

        overtime_today = (
            max((int(c.overtime_minutes or 0) for c in checkins_sorted), default=0)
            if (not org_settings or getattr(org_settings, 'overtime_enabled', True))
            else 0
        )
        eligible_ot_today = 0
        approved_late_today = _get_approved_late_arrival_time(employee, today)
        if org_settings and org_settings.check_out_time:
            if open_checkin is not None:
                eligible_ot_today = compute_overtime_minutes(
                    now_np.time(),
                    org_settings.check_out_time,
                    org_settings.overtime_grace_minutes,
                    first_check_in=first_checkin.check_in if first_checkin else None,
                    scheduled_check_in=org_settings.check_in_time,
                    total_worked_seconds=timing['live_elapsed_seconds'],
                    break_minutes=act_summary['break_minutes'],
                    org_settings=org_settings,
                    approved_late_arrival_time=approved_late_today,
                )
                live_credited = _resolve_approved_overtime(
                    employee, today, eligible_ot_today, org_settings
                )
                overtime_today = max(overtime_today, live_credited)
            else:
                last_co = next((c.check_out for c in reversed(checkins_sorted) if c.check_out), None)
                if last_co:
                    eligible_ot_today = compute_overtime_minutes(
                        last_co,
                        org_settings.check_out_time,
                        org_settings.overtime_grace_minutes,
                        first_check_in=first_checkin.check_in if first_checkin else None,
                        scheduled_check_in=org_settings.check_in_time,
                        total_worked_seconds=timing['completed_seconds'],
                        break_minutes=act_summary['break_minutes'],
                        org_settings=org_settings,
                        approved_late_arrival_time=approved_late_today,
                    )

        schedule_meta.update({
            'is_auto_checked_out_today': is_auto_checked_out_today,
            'overtime_minutes_today': overtime_today,
            'is_overtime_today': overtime_today > 0,
            'overtime_label_today': format_overtime_label(overtime_today),
            'eligible_overtime_minutes_today': int(eligible_ot_today),
        })

        return Response({
            'is_checked_in': open_checkin is not None,
            'check_in_time': str(open_checkin.check_in) if open_checkin and open_checkin.check_in else None,
            'first_check_in_time': str(first_checkin.check_in) if first_checkin and first_checkin.check_in else None,
            'has_checked_out_today': has_checked_out_today,
            'sessions_count': len(checkins_sorted),
            'completed_seconds_today': timing['completed_seconds'],
            'elapsed_seconds_today': timing['live_elapsed_seconds'],
            **schedule_meta,
        })


class AttendanceListAPIView(APIView):
    """Returns all attendance records for the organization."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not org:
            if user.organization.exists():
                org = user.organization.first()
            elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                from organization.models import Organization
                org = Organization.objects.first()
                
        if not org:
            return Response([])

        now_np = nepali_datetime.datetime.now()
        today_bs = now_np.date()
        now_time = now_np.time()

        org_settings = OrganizationSettings.objects.filter(organization=org).first()
        sync_auto_checkout_for_org(org, org_settings=org_settings, now_np=now_np)

        date_str = request.GET.get('date')
        employee_id = request.GET.get('employee')
        
        qs = Attendance.objects.filter(organization=org).select_related(
            'employee', 'employee__user'
        ).prefetch_related('check_ins_outs').order_by('-date')

        if employee_id:
            qs = qs.filter(employee_id=employee_id)

        if date_str:
            try:
                y, m, d = map(int, date_str.split('-'))
                qs = qs.filter(date=nepali_datetime.date(y, m, d))
            except Exception:
                pass
                
        start_date_str = request.GET.get('start_date')
        end_date_str = request.GET.get('end_date')
        if start_date_str and end_date_str:
            try:
                sy, sm, sd = map(int, start_date_str.split('-'))
                ey, em, ed = map(int, end_date_str.split('-'))
                qs = qs.filter(date__gte=nepali_datetime.date(sy, sm, sd), date__lte=nepali_datetime.date(ey, em, ed))
            except Exception:
                pass
        else:
            ny = request.GET.get('nepali_year')
            nm = request.GET.get('nepali_month')
            if ny and nm:
                try:
                    y = int(ny)
                    m = int(nm)
                    from calendar_app.utilities import total_days_in_month
                    days = total_days_in_month(y, m)
                    start_date = nepali_datetime.date(y, m, 1)
                    end_date = nepali_datetime.date(y, m, days)
                    qs = qs.filter(date__gte=start_date, date__lte=end_date)
                except Exception:
                    pass

        from rest_framework.pagination import PageNumberPagination
        paginator = PageNumberPagination()
        paginator.page_size = 50
        paginated_qs = paginator.paginate_queryset(qs, request)

        max_daily_break = int(
            org_settings.max_daily_break_minutes
            if org_settings and org_settings.max_daily_break_minutes is not None
            else 60
        )

        # Bulk-fetch WorkActivityLog & approved LateArrivalRequest rows for paginated records (no N+1)
        activities_by_key = {}
        approved_ot_today_by_emp = {}
        approved_late_by_key = {}
        if paginated_qs:
            emp_ids = {att.employee_id for att in paginated_qs}
            dates = [att.date for att in paginated_qs if att.date is not None]
            if emp_ids and dates:
                min_d = min(dates)
                max_d = max(dates)
                act_qs = WorkActivityLog.objects.filter(
                    organization=org,
                    employee_id__in=emp_ids,
                    date__gte=min_d,
                    date__lte=max_d,
                ).select_related('employee__user')
                for act in act_qs:
                    key = (act.employee_id, str(act.date))
                    activities_by_key.setdefault(key, []).append(act)
                for late_req in LateArrivalRequest.objects.filter(
                    organization=org,
                    employee_id__in=emp_ids,
                    requested_date__gte=min_d,
                    requested_date__lte=max_d,
                    status='approved',
                ):
                    approved_late_by_key[(late_req.employee_id, str(late_req.requested_date))] = late_req.expected_arrival_time
                if org_settings and getattr(org_settings, 'require_overtime_approval', True):
                    for ot_req in OvertimeRequest.objects.filter(
                        organization=org,
                        employee_id__in=emp_ids,
                        requested_date=today_bs,
                        status='approved',
                    ):
                        approved_ot_today_by_emp[ot_req.employee_id] = int(ot_req.approved_minutes or 0)

        result = []
        for att in paginated_qs:
            checkins = list(att.check_ins_outs.all())
            checkins_sorted = sorted(checkins, key=lambda x: x.id)
            
            first_ci = checkins_sorted[0] if checkins_sorted else None
            
            last_co = None
            for ci in reversed(checkins_sorted):
                if ci.check_out:
                    last_co = ci
                    break
            
            timing = _compute_session_seconds(checkins_sorted, att.date, today_bs, now_time)
            total_secs = timing['completed_seconds']

            # Read-only independent break/activity breakdown (never alters total_hours)
            day_acts = activities_by_key.get((att.employee_id, str(att.date)), [])
            act_summary = summarize_activities_for_day(
                day_acts,
                is_today=(att.date == today_bs),
                now_time=now_time,
                max_daily_break_minutes=max_daily_break,
            )

            approved_late_time = approved_late_by_key.get((att.employee_id, str(att.date)))
            day_overtime_minutes = max((int(c.overtime_minutes or 0) for c in checkins_sorted), default=0)
            if (
                timing['is_active_today']
                and org_settings
                and org_settings.check_out_time
            ):
                live_ot = compute_overtime_minutes(
                    now_time,
                    org_settings.check_out_time,
                    org_settings.overtime_grace_minutes,
                    first_check_in=first_ci.check_in if first_ci else None,
                    scheduled_check_in=org_settings.check_in_time,
                    total_worked_seconds=timing['live_elapsed_seconds'],
                    break_minutes=act_summary['break_minutes'],
                    org_settings=org_settings,
                    approved_late_arrival_time=approved_late_time,
                )
                live_credited = _resolve_approved_overtime(
                    att.employee,
                    att.date,
                    live_ot,
                    org_settings,
                    approved_override=approved_ot_today_by_emp.get(att.employee_id, 0)
                    if getattr(org_settings, 'require_overtime_approval', True)
                    else None,
                )
                day_overtime_minutes = max(day_overtime_minutes, live_credited)
            is_auto_checked_out = bool(last_co and last_co.is_auto_checked_out)

            total_hours = round(total_secs / 3600, 2)
            net_hours = round(max(0.0, total_hours - (act_summary['break_minutes'] / 60.0)), 2)

            history = []
            for ci_out in checkins_sorted:
                history.append({
                    'in': str(ci_out.check_in) if ci_out.check_in else None,
                    'out': str(ci_out.check_out) if ci_out.check_out else None,
                    'is_auto_checked_out': bool(ci_out.is_auto_checked_out),
                    'overtime_minutes': int(ci_out.overtime_minutes or 0),
                })
                
            result.append({
                'id': att.id,
                'employee_id': att.employee.id,
                'employee_name': att.employee.user.full_name if att.employee and att.employee.user else '',
                'date': str(att.date),
                'is_remote': att.is_remote,
                'check_in_time': str(first_ci.check_in) if first_ci and first_ci.check_in else None,
                'check_out_time': str(last_co.check_out) if last_co and last_co.check_out else None,
                'total_hours': total_hours,
                'net_hours': net_hours,
                'completed_seconds': total_secs,
                'has_open_session': timing['has_open_session'],
                'is_active_today': timing['is_active_today'],
                'live_elapsed_seconds': timing['live_elapsed_seconds'],
                'overtime_minutes': day_overtime_minutes,
                'is_overtime': day_overtime_minutes > 0,
                'overtime_label': format_overtime_label(day_overtime_minutes),
                'is_auto_checked_out': is_auto_checked_out,
                'is_late_approved': approved_late_time is not None,
                'approved_late_arrival_time': str(approved_late_time) if approved_late_time else None,
                'break_minutes': act_summary['break_minutes'],
                'work_activity_minutes': act_summary['work_activity_minutes'],
                'max_daily_break_minutes': max_daily_break,
                'is_high_break': act_summary['is_high_break'],
                'active_activity': act_summary['active_activity'],
                'activities': act_summary['activities'],
                'check_in_lat': str(att.check_in_lat) if att.check_in_lat else None,
                'check_in_lng': str(att.check_in_lng) if att.check_in_lng else None,
                'check_out_lat': str(att.check_out_lat) if att.check_out_lat else None,
                'check_out_lng': str(att.check_out_lng) if att.check_out_lng else None,
                'check_in_photo': request.build_absolute_uri(att.check_in_photo.url) if att.check_in_photo else None,
                'check_out_photo': request.build_absolute_uri(att.check_out_photo.url) if att.check_out_photo else None,
                'history': history,
            })
        
        return paginator.get_paginated_response(result)


# ─── Today Attendance Status (Admin) ─────────────────────────────────────────


class AdminTodayAttendanceStatusAPIView(APIView):
    """Admin: returns every org employee marked as present (with check-in time)
    or absent for today's Nepali date."""
    permission_classes = [IsAuthenticated, IsOrgAdmin]

    def get(self, request):
        user = request.user
        org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not org:
            if user.organization.exists():
                org = user.organization.first()
            elif getattr(user, 'is_superuser', False):
                from organization.models import Organization
                org = Organization.objects.first()

        if not org:
            return Response([])

        now_np = nepali_datetime.datetime.now()
        today = now_np.date()
        now_time = now_np.time()

        org_settings = OrganizationSettings.objects.filter(organization=org).first()
        sync_auto_checkout_for_org(org, org_settings=org_settings, now_np=now_np)
        max_daily_break = int(
            org_settings.max_daily_break_minutes
            if org_settings and org_settings.max_daily_break_minutes is not None
            else 60
        )

        # All employees in the org
        employees = Employee.objects.filter(
            post__department__organization=org
        ).select_related('user').order_by('user__first_name', 'user__last_name')

        # Today's attendance records keyed by employee_id
        today_records = {
            att.employee_id: att
            for att in Attendance.objects.filter(
                organization=org, date=today
            ).prefetch_related('check_ins_outs')
        }

        # Today's break/activity records keyed by employee_id (1 bulk query)
        today_acts_by_emp = {}
        for act in WorkActivityLog.objects.filter(
            organization=org, date=today
        ).select_related('employee__user'):
            today_acts_by_emp.setdefault(act.employee_id, []).append(act)

        result = []
        for emp in employees:
            att = today_records.get(emp.id)
            check_in_time = None
            if att:
                first_ci = att.check_ins_outs.order_by('id').first()
                if first_ci and first_ci.check_in:
                    check_in_time = str(first_ci.check_in)

            act_summary = summarize_activities_for_day(
                today_acts_by_emp.get(emp.id, []),
                is_today=True,
                now_time=now_time,
                max_daily_break_minutes=max_daily_break,
            )

            result.append({
                'employee_id': emp.id,
                'employee_name': emp.user.full_name if emp.user else '',
                'is_present': att is not None,
                'check_in_time': check_in_time,
                'date': str(today),
                'active_activity': act_summary['active_activity'],
                'today_break_minutes': act_summary['break_minutes'],
                'today_work_activity_minutes': act_summary['work_activity_minutes'],
                'is_high_break_today': act_summary['is_high_break'],
            })

        return Response(result)


# ─── Punctuality Champions (Monthly, Admin) ──────────────────────────────────


NEPALI_MONTHS = [
    '', 'Baishakh', 'Jestha', 'Ashadh', 'Shrawan', 'Bhadra', 'Ashwin',
    'Kartik', 'Mangsir', 'Poush', 'Magh', 'Falgun', 'Chaitra',
]

ON_TIME_START = 10 * 60       # 10:00 AM in minutes
ON_TIME_END   = 10 * 60 + 30  # 10:30 AM in minutes


class AdminPunctualityChampionsAPIView(APIView):
    """Admin: returns employees who qualify as Punctuality Champions for the
    current (or requested) Nepali month.

    Criteria (ALL must be met):
      1. Attended every working day (Sun–Fri), excluding approved-leave days.
      2. Every check-in was within 10:00–10:30 AM.
      3. Filed zero AttendanceCorrectionRequests this month.
    """
    permission_classes = [IsAuthenticated, IsOrgAdmin]

    def get(self, request):
        user = request.user
        org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not org:
            if user.organization.exists():
                org = user.organization.first()
            elif getattr(user, 'is_superuser', False):
                from organization.models import Organization
                org = Organization.objects.first()

        if not org:
            return Response({'month_name': '', 'working_days': 0, 'champions': []})

        today = nepali_datetime.date.today()
        year  = int(request.GET.get('nepali_year',  today.year))
        month = int(request.GET.get('nepali_month', today.month))

        # ── Build list of working days up to today ──────────────────────────
        from calendar_app.utilities import total_days_in_month
        total_days = total_days_in_month(year, month)
        last_day   = min(total_days, today.day if (year == today.year and month == today.month) else total_days)

        working_dates = []
        for day in range(1, last_day + 1):
            d = nepali_datetime.date(year, month, day)
            if d.weekday() != 6:          # 6 = Saturday (off-day)
                working_dates.append(d)

        if not working_dates:
            return Response({'month_name': f'{NEPALI_MONTHS[month]} {year}',
                             'working_days': 0, 'champions': []})

        start_date = nepali_datetime.date(year, month, 1)
        end_date   = nepali_datetime.date(year, month, last_day)

        # ── Fetch all employees in org ──────────────────────────────────────
        employees = Employee.objects.filter(
            post__department__organization=org
        ).select_related('user')

        # ── Fetch all attendance records for the month (bulk) ───────────────
        att_qs = Attendance.objects.filter(
            organization=org,
            date__gte=start_date,
            date__lte=end_date,
        ).prefetch_related('check_ins_outs')

        # Key: (employee_id, year, month, day) → Attendance
        att_map = {}
        for att in att_qs:
            d = att.date
            att_map[(att.employee_id, d.year, d.month, d.day)] = att

        # ── Fetch approved leaves for the month (bulk) ──────────────────────
        from leave_management.models import LeaveRequest
        leave_qs = LeaveRequest.objects.filter(
            organization=org,
            is_approved=True,
            from_date__lte=end_date,
            till_date__gte=start_date,
        )

        # Key: employee_id → set of covered nepali dates
        leave_dates_map: dict[int, set] = {}
        for lr in leave_qs:
            eid = lr.employee_id
            if eid not in leave_dates_map:
                leave_dates_map[eid] = set()
            # Enumerate each date covered by the leave within the month window
            cur = max(lr.from_date, start_date)
            end = min(lr.till_date, end_date)
            while cur <= end:
                leave_dates_map[eid].add((cur.year, cur.month, cur.day))
                # advance one day using python date arithmetic via weekday trick
                try:
                    cur = nepali_datetime.date(cur.year, cur.month, cur.day + 1)
                except Exception:
                    # day overflow → next month; safe to break
                    break

        # ── Fetch correction requests for the month (bulk) ──────────────────
        correction_qs = AttendanceCorrectionRequest.objects.filter(
            employee__post__department__organization=org,
            requested_date__gte=start_date,
            requested_date__lte=end_date,
        )
        employees_with_corrections = set(correction_qs.values_list('employee_id', flat=True))

        # ── Fetch approved late arrivals for the month (bulk) ───────────────
        approved_late_map = {}
        for lr_late in LateArrivalRequest.objects.filter(
            organization=org,
            status='approved',
            requested_date__gte=start_date,
            requested_date__lte=end_date,
        ):
            ld = lr_late.requested_date
            approved_late_map[(lr_late.employee_id, ld.year, ld.month, ld.day)] = lr_late.expected_arrival_time

        # ── Evaluate each employee ──────────────────────────────────────────
        champions = []
        for emp in employees:
            # Criterion 3: no correction requests
            if emp.id in employees_with_corrections:
                continue

            leave_dates = leave_dates_map.get(emp.id, set())

            # Effective working days = working days not on leave
            effective_days = [d for d in working_dates
                              if (d.year, d.month, d.day) not in leave_dates]

            if not effective_days:
                # All working days were on approved leave — edge case, skip
                continue

            attended_days   = 0
            punctual_days   = 0
            qualified       = True

            for d in effective_days:
                att = att_map.get((emp.id, d.year, d.month, d.day))
                if att is None:
                    # Missed a working day with no approved leave → disqualify
                    qualified = False
                    break

                attended_days += 1

                # Check punctuality: first check-in must be in 10:00–10:30 AM, OR excused by an approved LateArrivalRequest
                first_ci = att.check_ins_outs.order_by('id').first()
                if first_ci and first_ci.check_in:
                    h = first_ci.check_in.hour
                    m = first_ci.check_in.minute
                    total_min = h * 60 + m
                    excused_time = approved_late_map.get((emp.id, d.year, d.month, d.day))
                    if (ON_TIME_START <= total_min <= ON_TIME_END) or (
                        excused_time is not None and first_ci.check_in <= excused_time
                    ):
                        punctual_days += 1
                    else:
                        qualified = False
                        break
                else:
                    # No check-in time recorded → not punctual
                    qualified = False
                    break

            if qualified and attended_days == len(effective_days):
                champions.append({
                    'employee_id':   emp.id,
                    'employee_name': emp.user.full_name if emp.user else '',
                    'attended_days': attended_days,
                    'punctual_days': punctual_days,
                })

        return Response({
            'month_name':   f'{NEPALI_MONTHS[month]} {year}',
            'working_days': len(working_dates),
            'champions':    champions,
        })


# ─── Remote Work Permission Views ─────────────────────────────────────────────



class RemoteWorkPermissionListAPIView(APIView):
    """Admin: list every employee in the org with their remote-permission status."""
    permission_classes = [IsAuthenticated, IsOrgAdmin]

    def get(self, request):
        user = request.user
        organization = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not organization:
            if user.organization.exists():
                organization = user.organization.first()
            elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                from organization.models import Organization
                organization = Organization.objects.first()
                
        if not organization:
            return Response([])

        employees = Employee.objects.filter(post__department__organization=organization)
        result = []
        for emp in employees:
            perm = RemoteWorkPermission.objects.filter(employee=emp).first()
            r_status = perm.get_status() if perm else 'inactive'
            has_perm = r_status == 'active'
            show_coords = r_status in ('active', 'scheduled') and perm is not None
            result.append({
                'employee_id': emp.id,
                'employee_name': emp.user.full_name if emp.user else '',
                'has_remote_permission': has_perm,
                'remote_status': r_status,
                'remote_lat': perm.remote_lat if show_coords else None,
                'remote_lng': perm.remote_lng if show_coords else None,
                'from_date': str(perm.from_date) if (show_coords and perm.from_date) else None,
                'to_date': str(perm.to_date) if (show_coords and perm.to_date) else None,
            })
        return Response(result)


class AdminSetRemoteWorkPermissionAPIView(APIView):
    """Admin: create/update or remove one employee's approved remote spot."""
    permission_classes = [IsAuthenticated, IsOrgAdmin]

    def _get_org(self, request):
        user = request.user
        org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not org:
            if user.organization.exists():
                org = user.organization.first()
            elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                from organization.models import Organization
                org = Organization.objects.first()
        return org

    def _parse_optional_bs_date(self, raw_val, label):
        if raw_val is None or (isinstance(raw_val, str) and not raw_val.strip()):
            return None
        parts = str(raw_val).strip().replace('/', '-').split('-')
        if len(parts) != 3:
            raise ValueError(f'Invalid {label} format. Expected YYYY-MM-DD (B.S.).')
        y, m, d = map(int, parts)
        return nepali_datetime.date(y, m, d)

    def post(self, request, employee_id):
        org = self._get_org(request)
        try:
            employee = Employee.objects.get(id=employee_id, post__department__organization=org)
        except Employee.DoesNotExist:
            return Response({'error': 'Employee not found'}, status=status.HTTP_404_NOT_FOUND)

        lat = request.data.get('latitude')
        lng = request.data.get('longitude')
        if lat is None or lng is None:
            return Response({'error': 'Latitude and longitude are required.'},
                            status=status.HTTP_400_BAD_REQUEST)
        try:
            lat_f = float(lat)
            lng_f = float(lng)
        except (ValueError, TypeError):
            return Response({'error': 'Latitude and longitude must be valid numbers.'},
                            status=status.HTTP_400_BAD_REQUEST)
        if not (-90.0 <= lat_f <= 90.0) or not (-180.0 <= lng_f <= 180.0):
            return Response({'error': 'Latitude must be between -90 and 90 and longitude between -180 and 180.'},
                            status=status.HTTP_400_BAD_REQUEST)
        if lat_f == 0.0 and lng_f == 0.0:
            return Response({'error': 'Valid non-zero GPS coordinates are required.'},
                            status=status.HTTP_400_BAD_REQUEST)

        try:
            from_date = self._parse_optional_bs_date(request.data.get('from_date'), 'From Date')
            to_date = self._parse_optional_bs_date(request.data.get('to_date'), 'To Date')
        except ValueError as ve:
            return Response({'error': str(ve)}, status=status.HTTP_400_BAD_REQUEST)

        if (from_date and not to_date) or (to_date and not from_date):
            return Response(
                {'error': 'Provide both From Date and To Date for date-bound WFH, or leave both empty for permanent WFH.'},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if from_date and to_date:
            if to_date < from_date:
                return Response({'error': 'To Date cannot be earlier than From Date.'},
                                status=status.HTTP_400_BAD_REQUEST)
            if to_date < nepali_datetime.date.today():
                return Response({'error': 'To Date cannot be in the past.'},
                                status=status.HTTP_400_BAD_REQUEST)

        perm, _ = RemoteWorkPermission.objects.get_or_create(employee=employee)
        perm.remote_lat = lat_f
        perm.remote_lng = lng_f
        perm.from_date = from_date
        perm.to_date = to_date
        perm.is_allowed = True
        perm.save()
        return Response(RemoteWorkPermissionSerializer(perm).data)

    def delete(self, request, employee_id):
        org = self._get_org(request)
        try:
            employee = Employee.objects.get(id=employee_id, post__department__organization=org)
        except Employee.DoesNotExist:
            return Response({'error': 'Employee not found'}, status=status.HTTP_404_NOT_FOUND)

        RemoteWorkPermission.objects.filter(employee=employee).delete()
        return Response(status=status.HTTP_204_NO_CONTENT)

class MyRemoteWorkPermissionAPIView(APIView):
    """Employee: check their own remote-approval status and any pending request (read-only)."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        employee = getattr(request.user, 'employee', None)
        perm = RemoteWorkPermission.objects.filter(employee=employee).first() if employee else None
        r_status = perm.get_status() if perm else 'inactive'
        has_perm = r_status == 'active'
        show_window = r_status in ('active', 'scheduled') and perm is not None

        pending_req = None
        if employee:
            pending_obj = (
                RemoteWorkRequest.objects.filter(employee=employee, status='pending')
                .order_by('-created_at')
                .first()
            )
            if pending_obj:
                pending_req = {
                    'id': pending_obj.id,
                    'latitude': pending_obj.latitude,
                    'longitude': pending_obj.longitude,
                    'from_date': str(pending_obj.from_date) if pending_obj.from_date else None,
                    'to_date': str(pending_obj.to_date) if pending_obj.to_date else None,
                    'reason': pending_obj.reason,
                    'created_at': pending_obj.created_at,
                }

        return Response({
            'has_remote_permission': has_perm,
            'remote_status': r_status,
            'remote_lat': perm.remote_lat if show_window else None,
            'remote_lng': perm.remote_lng if show_window else None,
            'from_date': str(perm.from_date) if (show_window and perm.from_date) else None,
            'to_date': str(perm.to_date) if (show_window and perm.to_date) else None,
            'has_pending_request': pending_req is not None,
            'pending_request': pending_req,
        })


class GenerateAttendanceReportAPIView(APIView):
    permission_classes = [AllowAny]

    def get(self, request):
        # Authenticate via Header or Query Token
        user = request.user
        if not user or not user.is_authenticated:
            token = request.GET.get('token')
            if token:
                try:
                    from rest_framework_simplejwt.authentication import JWTAuthentication
                    validated = JWTAuthentication().get_validated_token(token)
                    user = JWTAuthentication().get_user(validated)
                except Exception:
                    pass
        if not user or not user.is_authenticated:
            return Response({'error': 'Authentication credentials were not provided.'}, status=status.HTTP_401_UNAUTHORIZED)

        if not (user.is_superuser or getattr(user, 'is_hr', False) or user.organization.exists() or (hasattr(user, 'employee') and getattr(user.employee, 'organization', None) and user.employee.organization.admin_users.filter(id=user.id).exists())):
            return Response({'error': 'You do not have permission to generate this report.'}, status=status.HTTP_403_FORBIDDEN)

        year_str = request.GET.get('year')
        month_str = request.GET.get('month')
        if not year_str or not month_str:
            return Response({'error': 'Year and month query parameters are required.'}, status=status.HTTP_400_BAD_REQUEST)

        try:
            year = int(year_str)
            month = int(month_str)
        except ValueError:
            return Response({'error': 'Year and month must be valid integers.'}, status=status.HTTP_400_BAD_REQUEST)

        organization = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not organization:
            if user.organization.exists():
                organization = user.organization.first()
            elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                from organization.models import Organization
                organization = Organization.objects.first()

        if organization:
            sync_auto_checkout_for_org(organization)
            employees = Employee.objects.filter(post__department__organization=organization)
        else:
            employees = Employee.objects.all()

        import csv
        from django.http import HttpResponse
        response = HttpResponse(content_type='text/csv')
        response['Content-Disposition'] = f'attachment; filename="attendance_report_{year}_{month}.csv"'

        writer = csv.writer(response)
        writer.writerow([
            'Employee Name',
            'Email',
            'Total Present (Month)',
            'Paid Leaves (Month)',
            'Unpaid Leaves (Month)',
            'Half Leaves (Month)',
            'Total Working Hours (Month)',
            'Total Work Activity (Month)',
            'Total Break Time (Month)',
            'Net Active Hours (Month)',
            'Total Overtime (Month)',
            'Approved Late Arrivals',
        ])

        from leave_management.models import LeaveRequest

        for employee in employees:
            present = Attendance.get_no_of_present_days(employee, year, month)
            paid_leaves = LeaveRequest.get_total_paid_leaves(employee, year, month)
            unpaid_leaves = LeaveRequest.get_total_unpaid_leaves(employee, year, month)
            half_leaves = LeaveRequest.get_total_half_leaves(employee, year, month)

            # Calculate total working hours, independent work activity, break time & overtime in the month
            all_attendances = Attendance.objects.filter(employee=employee).prefetch_related('check_ins_outs')
            monthly_attendances = [a for a in all_attendances if getattr(a.date, 'year', None) == year and getattr(a.date, 'month', None) == month]

            monthly_acts = [
                act for act in WorkActivityLog.objects.filter(employee=employee)
                if getattr(act.date, 'year', None) == year and getattr(act.date, 'month', None) == month
            ]
            breaks_by_date = {}
            total_work_act_mins = 0
            total_break_mins = 0
            for act in monthly_acts:
                mins = int(act.duration_minutes or 0)
                if act.is_break:
                    dkey = str(act.date)
                    breaks_by_date[dkey] = breaks_by_date.get(dkey, 0) + mins
                    total_break_mins += mins
                else:
                    total_work_act_mins += mins

            # Sum clamped daily net seconds so breaks on missed-checkout (0h) days never reduce other days' net hours
            total_sec = 0
            net_sec = 0
            for att in monthly_attendances:
                day_gross_sec = int(att.total_working_hours[1] or 0)
                day_brk_mins = breaks_by_date.get(str(att.date), 0)
                total_sec += day_gross_sec
                net_sec += max(0, day_gross_sec - (day_brk_mins * 60))

            h = int(total_sec // 3600)
            m = int((total_sec % 3600) // 60)

            wa_h, wa_m = divmod(total_work_act_mins, 60)
            wa_str = f'{wa_h}h {wa_m}m' if wa_h > 0 else f'{wa_m}m'

            brk_h, brk_m = divmod(total_break_mins, 60)
            brk_str = f'{brk_h}h {brk_m}m' if brk_h > 0 else f'{brk_m}m'

            net_h = int(net_sec // 3600)
            net_m = int((net_sec % 3600) // 60)

            total_ot_mins = sum(
                max((int(c.overtime_minutes or 0) for c in a.check_ins_outs.all()), default=0)
                for a in monthly_attendances
            )
            ot_h, ot_m = divmod(total_ot_mins, 60)
            ot_str = f'{ot_h}h {ot_m}m' if ot_h > 0 else f'{ot_m}m'

            approved_late_count = sum(
                1
                for lr in LateArrivalRequest.objects.filter(employee=employee, status='approved')
                if getattr(lr.requested_date, 'year', None) == year
                and getattr(lr.requested_date, 'month', None) == month
            )

            writer.writerow([
                str(employee),
                employee.user.email,
                present,
                paid_leaves,
                unpaid_leaves,
                half_leaves,
                f'{h}h {m}m',
                wa_str,
                brk_str,
                f'{net_h}h {net_m}m',
                ot_str,
                approved_late_count,
            ])

        return response


class MyMonthlyAttendanceReportAPIView(APIView):
    """
    Allows an authenticated employee to download a detailed day-by-day CSV
    of ONLY their own attendance for a given Nepali (B.S.) year and month.
    """
    permission_classes = [AllowAny]

    def get(self, request):
        user = request.user
        if not user or not user.is_authenticated:
            token = request.GET.get('token')
            if token:
                try:
                    from rest_framework_simplejwt.authentication import JWTAuthentication
                    validated = JWTAuthentication().get_validated_token(token)
                    user = JWTAuthentication().get_user(validated)
                except Exception:
                    pass
        if not user or not user.is_authenticated:
            return Response(
                {'error': 'Authentication credentials were not provided.'},
                status=status.HTTP_401_UNAUTHORIZED,
            )

        employee = getattr(user, 'employee', None)
        if not employee:
            return Response(
                {'error': 'No employee profile is linked to this account.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        now_np = nepali_datetime.datetime.now()
        year_str = request.GET.get('year') or request.GET.get('nepali_year')
        month_str = request.GET.get('month') or request.GET.get('nepali_month')
        try:
            year = int(year_str) if year_str else now_np.year
            month = int(month_str) if month_str else now_np.month
        except ValueError:
            return Response(
                {'error': 'Year and month must be valid integers.'},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if not (1 <= month <= 12):
            return Response(
                {'error': 'Month must be between 1 and 12.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        org = getattr(employee, 'organization', None)
        if org:
            sync_auto_checkout_for_org(org, now_np=now_np)

        all_attendances = (
            Attendance.objects.filter(employee=employee)
            .prefetch_related('check_ins_outs')
            .order_by('date')
        )
        monthly_attendances = [
            a for a in all_attendances
            if getattr(a.date, 'year', None) == year and getattr(a.date, 'month', None) == month
        ]

        # Group break and work activity minutes by B.S. date string
        monthly_acts = [
            act for act in WorkActivityLog.objects.filter(employee=employee)
            if getattr(act.date, 'year', None) == year and getattr(act.date, 'month', None) == month
        ]
        breaks_by_date = {}
        work_act_by_date = {}
        for act in monthly_acts:
            dkey = str(act.date)
            mins = int(act.duration_minutes or 0)
            if act.is_break:
                breaks_by_date[dkey] = breaks_by_date.get(dkey, 0) + mins
            else:
                work_act_by_date[dkey] = work_act_by_date.get(dkey, 0) + mins

        approved_late_dates = {
            str(lr.requested_date)
            for lr in LateArrivalRequest.objects.filter(employee=employee, status='approved')
            if getattr(lr.requested_date, 'year', None) == year
            and getattr(lr.requested_date, 'month', None) == month
        }

        def _fmt_hm(total_minutes):
            h_val, m_val = divmod(max(0, int(total_minutes)), 60)
            return f'{h_val}h {m_val}m' if h_val > 0 else f'{m_val}m'

        def _fmt_time(t):
            if not t:
                return '-'
            return str(t).split('.')[0]

        import re
        from django.http import HttpResponse
        safe_name = re.sub(r'[^a-zA-Z0-9]+', '_', str(employee)).strip('_').lower() or 'employee'
        filename = f'my_attendance_{safe_name}_{year}_{month:02d}.csv'

        response = HttpResponse(content_type='text/csv')
        response['Content-Disposition'] = f'attachment; filename="{filename}"'

        writer = csv.writer(response)
        writer.writerow([
            'Date (B.S.)',
            'Check-In Time',
            'Check-Out Time',
            'Work Mode',
            'Gross Hours',
            'Work Activity',
            'Break Time',
            'Net Active Hours',
            'Overtime',
            'Status',
        ])

        today_bs = now_np.date()
        total_gross_sec = 0
        total_net_sec = 0
        total_work_act_mins = 0
        total_break_mins = 0
        total_ot_mins = 0
        present_days = 0

        for att in monthly_attendances:
            cios = list(att.check_ins_outs.all().order_by('id'))
            if not cios:
                continue
            present_days += 1
            first_in = cios[0].check_in
            last_closed = next((c for c in reversed(cios) if c.check_out is not None), None)
            has_open = any(c.check_out is None for c in cios)
            is_auto = any(getattr(c, 'is_auto_checked_out', False) for c in cios)

            gross_sec = int(att.total_working_hours[1] or 0)
            total_gross_sec += gross_sec
            day_work_act_mins = work_act_by_date.get(str(att.date), 0)
            total_work_act_mins += day_work_act_mins
            day_break_mins = breaks_by_date.get(str(att.date), 0)
            total_break_mins += day_break_mins
            net_sec = max(0, gross_sec - (day_break_mins * 60))
            total_net_sec += net_sec

            day_ot_mins = max((int(c.overtime_minutes or 0) for c in cios), default=0)
            total_ot_mins += day_ot_mins

            if att.date == today_bs and has_open:
                day_status = 'Active (Clocked In)'
            elif has_open and last_closed is None:
                day_status = 'Missed Check-Out'
            elif is_auto:
                day_status = 'Auto Checked Out'
            else:
                day_status = 'Present'
            if str(att.date) in approved_late_dates:
                day_status = f'{day_status} (Late Approved)'

            writer.writerow([
                str(att.date),
                _fmt_time(first_in),
                _fmt_time(last_closed.check_out if last_closed else None),
                'Remote (WFH)' if att.is_remote else 'In-Office',
                f'{gross_sec / 3600:.2f}h',
                _fmt_hm(day_work_act_mins),
                _fmt_hm(day_break_mins),
                f'{net_sec / 3600:.2f}h',
                f'+{_fmt_hm(day_ot_mins)}' if day_ot_mins > 0 else '0m',
                day_status,
            ])

        writer.writerow([])
        writer.writerow(['Monthly Summary'])
        writer.writerow(['Employee', str(employee)])
        writer.writerow(['Email', user.email])
        writer.writerow(['Period (B.S.)', f'{year}-{month:02d}'])
        writer.writerow(['Days Present', present_days])
        writer.writerow(['Total Gross Hours', _fmt_hm(total_gross_sec // 60)])
        writer.writerow(['Total Work Activity', _fmt_hm(total_work_act_mins)])
        writer.writerow(['Total Break Time', _fmt_hm(total_break_mins)])
        writer.writerow(['Total Net Active Hours', _fmt_hm(total_net_sec // 60)])
        writer.writerow(['Total Overtime', f'+{_fmt_hm(total_ot_mins)}' if total_ot_mins > 0 else '0m'])

        return response


class RemoteWorkRequestListCreateAPIView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        
        # If user is admin, they see all pending requests for their org
        if getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False) or (hasattr(user, 'employee') and user.employee.canManage):
            # Org admin logic
            org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
            if not org:
                if user.organization.exists():
                    org = user.organization.first()
                elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                    from organization.models import Organization
                    org = Organization.objects.first()
            
            if not org:
                return Response([])
                
            qs = RemoteWorkRequest.objects.filter(employee__post__department__organization=org, status='pending').order_by('-created_at')
        else:
            # Normal employee sees their own requests
            if not hasattr(user, 'employee'):
                return Response({"error": "No employee profile."}, status=status.HTTP_400_BAD_REQUEST)
            qs = RemoteWorkRequest.objects.filter(employee=user.employee).order_by('-created_at')
            
        serializer = RemoteWorkRequestSerializer(qs, many=True)
        return Response(serializer.data)

    def post(self, request):
        if is_admin_user(request.user):
            return Response({"error": "Remote work requests are reserved for employee staff members only."},
                            status=status.HTTP_403_FORBIDDEN)

        try:
            employee = request.user.employee
        except Exception:
            return Response({"error": "No employee profile."}, status=status.HTTP_400_BAD_REQUEST)
        
        if RemoteWorkRequest.objects.filter(employee=employee, status='pending').exists():
            return Response(
                {"error": "You already have a pending remote work request awaiting admin approval."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        serializer = RemoteWorkRequestSerializer(data=request.data)
        if serializer.is_valid():
            req_obj = serializer.save(employee=employee, status='pending')
            date_window = (
                f" ({req_obj.from_date} to {req_obj.to_date})"
                if req_obj.from_date and req_obj.to_date
                else ""
            )

            # Send Notification to Admins
            org = getattr(employee, 'organization', None)
            if org:
                admins = org.admin_users.all()
                from notification.fcm import notify_user
                for admin in admins:
                    notify_user(
                        user=admin,
                        notification_type='task',
                        title='New Remote Work Request',
                        body=f"{employee.user.full_name} has requested remote work permission{date_window}.",
                        reference_id=req_obj.id
                    )

            return Response(serializer.data, status=status.HTTP_201_CREATED)
        return Response(serializer.errors, status=status.HTTP_400_BAD_REQUEST)


class AdminApproveRejectRemoteWorkAPIView(APIView):
    permission_classes = [IsAuthenticated, IsOrgAdmin]

    def _get_org(self, user):
        org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not org:
            if user.organization.exists():
                org = user.organization.first()
            elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                from organization.models import Organization
                org = Organization.objects.first()
        return org

    def post(self, request, pk):
        try:
            req_obj = RemoteWorkRequest.objects.select_related('employee__user', 'employee__post__department').get(id=pk)
        except RemoteWorkRequest.DoesNotExist:
            return Response({"error": "Request not found."}, status=status.HTTP_404_NOT_FOUND)

        admin_org = self._get_org(request.user)
        emp_org = getattr(req_obj.employee, 'organization', None) if req_obj.employee else None
        if admin_org and emp_org and admin_org.id != emp_org.id:
            return Response({"error": "You do not have permission to manage this remote request."},
                            status=status.HTTP_403_FORBIDDEN)
            
        action = request.data.get('status')
        if action not in ['approved', 'rejected']:
            return Response({"error": "Invalid status."}, status=status.HTTP_400_BAD_REQUEST)
            
        req_obj.status = action
        req_obj.save()
        
        if action == 'approved':
            # Grant date-bound (or permanent) remote permission
            perm, _ = RemoteWorkPermission.objects.get_or_create(employee=req_obj.employee)
            perm.remote_lat = req_obj.latitude
            perm.remote_lng = req_obj.longitude
            perm.from_date = req_obj.from_date
            perm.to_date = req_obj.to_date
            perm.is_allowed = True
            perm.save()

        date_window = (
            f" for {req_obj.from_date} to {req_obj.to_date}"
            if req_obj.from_date and req_obj.to_date
            else ""
        )

        # Send Notification to Employee
        from notification.fcm import notify_user
        notify_user(
            user=req_obj.employee.user,
            notification_type='task',
            title='Remote Work Request Updated',
            body=f"Your remote work request{date_window} was {action}.",
            reference_id=req_obj.id
        )
        
        return Response({"message": f"Request {action} successfully."})


# ─── Attendance Correction Request ───────────────────────────────────────────

class CorrectionRequestListCreateAPIView(generics.ListCreateAPIView):
    """
    GET  — Employee: own requests. Admin: all pending requests.
    POST — Employee submits a correction request.
    """
    permission_classes = [IsAuthenticated]
    serializer_class = AttendanceCorrectionRequestSerializer

    def get_queryset(self):
        user = self.request.user
        is_admin = user.organization.exists() or user.is_superuser
        if is_admin:
            status_filter = self.request.query_params.get('status', None)
            qs = AttendanceCorrectionRequest.objects.select_related('employee__user')
            if status_filter:
                qs = qs.filter(status=status_filter)
            return qs
        # Employee sees only their own
        try:
            employee = Employee.objects.get(user=user)
            return AttendanceCorrectionRequest.objects.filter(employee=employee)
        except Employee.DoesNotExist:
            return AttendanceCorrectionRequest.objects.none()

    def perform_create(self, serializer):
        if is_admin_user(self.request.user):
            from rest_framework.exceptions import PermissionDenied
            raise PermissionDenied('Attendance correction requests are reserved for employee staff members only.')

        try:
            employee = Employee.objects.get(user=self.request.user)
        except Employee.DoesNotExist:
            from rest_framework.exceptions import PermissionDenied
            raise PermissionDenied('No employee profile found for this user.')
        serializer.save(employee=employee)


class AdminCorrectionRequestActionAPIView(APIView):
    """
    PATCH /attendance/correction-requests/<pk>/action/
    Admin approves or rejects a correction request.
    On approval, auto-creates Attendance + CheckInOut for the requested date.
    """
    permission_classes = [IsAuthenticated, IsOrgAdmin]

    def patch(self, request, pk):
        try:
            req_obj = AttendanceCorrectionRequest.objects.select_related('employee__user').get(pk=pk)
        except AttendanceCorrectionRequest.DoesNotExist:
            return Response({'error': 'Not found.'}, status=status.HTTP_404_NOT_FOUND)

        action = request.data.get('status')
        if action not in ['approved', 'rejected']:
            return Response({'error': 'status must be "approved" or "rejected".'}, status=status.HTTP_400_BAD_REQUEST)

        if action == 'approved' and req_obj.requested_date > nepali_datetime.date.today():
            return Response(
                {'error': 'Cannot approve an attendance correction for a future date.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        req_obj.status = action
        req_obj.admin_note = request.data.get('admin_note', '')
        req_obj.reviewed_by = request.user
        req_obj.save()

        if action == 'approved':
            employee = req_obj.employee
            org = employee.organization
            if org:
                attendance, _ = Attendance.objects.get_or_create(
                    organization=org,
                    employee=employee,
                    date=req_obj.requested_date,
                )
                # Clear existing CheckInOut entries since this correction overrides the day
                attendance.check_ins_outs.all().delete()
                
                cin = req_obj.requested_check_in
                cout = req_obj.requested_check_out
                if cin and cout and cout < cin and cout.hour < 12 and cin.hour >= 8:
                    import datetime as _dt
                    cout = _dt.time(cout.hour + 12, cout.minute, cout.second)
                    req_obj.requested_check_out = cout
                    req_obj.save(update_fields=['requested_check_out'])

                # Compute overtime for approved correction using the Global Overtime Policy
                corr_ot_mins = 0
                org_settings = OrganizationSettings.objects.filter(organization=org).first()
                if (
                    cout
                    and org_settings
                    and org_settings.check_out_time
                ):
                    import datetime as _dt_corr
                    existing_cios = list(attendance.check_ins_outs.all().order_by('id'))
                    existing_secs = attendance.total_working_hours[1]
                    new_secs = 0.0
                    if cin and cout:
                        base_d = _dt_corr.date(2000, 1, 1)
                        d_in = _dt_corr.datetime.combine(base_d, cin)
                        d_out = _dt_corr.datetime.combine(base_d, cout)
                        if d_out < d_in:
                            d_out += _dt_corr.timedelta(days=1)
                        new_secs = (d_out - d_in).total_seconds()
                    earliest_ci = min(
                        [c.check_in for c in existing_cios if c.check_in] + ([cin] if cin else []),
                        default=cin,
                    )
                    corr_break_mins = sum(
                        int(act.duration_minutes or 0)
                        for act in WorkActivityLog.objects.filter(
                            employee=req_obj.employee,
                            date=req_obj.requested_date,
                            is_break=True,
                        )
                    )
                    approved_late_corr = _get_approved_late_arrival_time(
                        req_obj.employee, req_obj.requested_date
                    )
                    raw_corr_ot = compute_overtime_minutes(
                        cout,
                        org_settings.check_out_time,
                        org_settings.overtime_grace_minutes,
                        first_check_in=earliest_ci,
                        scheduled_check_in=org_settings.check_in_time,
                        total_worked_seconds=existing_secs + new_secs,
                        break_minutes=corr_break_mins,
                        org_settings=org_settings,
                        approved_late_arrival_time=approved_late_corr,
                    )
                    corr_ot_mins = _resolve_approved_overtime(
                        req_obj.employee,
                        req_obj.requested_date,
                        raw_corr_ot,
                        org_settings,
                    )

                # Create CheckInOut entry
                CheckInOut.objects.create(
                    attendance=attendance,
                    check_in=cin,
                    check_out=cout,
                    overtime_minutes=corr_ot_mins,
                )

        # Notify employee
        try:
            from notification.fcm import notify_user
            notify_user(
                user=req_obj.employee.user,
                notification_type='task',
                title='Attendance Correction Updated',
                body=f'Your attendance correction for {req_obj.requested_date} was {action}.',
                reference_id=req_obj.id,
            )
        except Exception:
            pass

        serializer = AttendanceCorrectionRequestSerializer(req_obj)
        return Response(serializer.data)


class CorrectionMonthlySummaryAPIView(APIView):
    """
    GET /api/attendance/correction-requests/monthly-summary/?nepali_year=2083&nepali_month=8
    Returns monthly attendance correction usage, free threshold, and performance drop warning info.
    """
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        nepali_year = request.query_params.get('nepali_year')
        nepali_month = request.query_params.get('nepali_month')
        employee_id = request.query_params.get('employee_id')

        is_admin = bool(
            getattr(user, 'is_superuser', False)
            or user.organization.exists()
            or getattr(user, 'is_hr', False)
        )

        target_employee = None
        org_settings = None

        if is_admin and employee_id:
            target_employee = Employee.objects.filter(pk=employee_id).first()
            if not target_employee:
                return Response({'error': 'Employee not found.'}, status=status.HTTP_404_NOT_FOUND)
        else:
            try:
                target_employee = Employee.objects.get(user=user)
            except Employee.DoesNotExist:
                target_employee = None

        if target_employee is None:
            org = user.organization.first()
            if not org and getattr(user, 'is_superuser', False):
                from organization.models import Organization
                org = Organization.objects.first()
            if org:
                org_settings = OrganizationSettings.objects.filter(organization=org).first()

        stats = get_monthly_correction_stats(
            employee=target_employee,
            nepali_year=nepali_year,
            nepali_month=nepali_month,
            org_settings=org_settings,
        )
        return Response(stats, status=status.HTTP_200_OK)


# ─── Independent Break & Work Activity Tracker ───────────────────────────────


class WorkActivityListAPIView(APIView):
    """
    GET /api/attendance/activities/
    - Employee: returns own breaks & work activities (filterable by date or nepali_year/nepali_month).
    - Admin: returns organization activities (filterable by employee, date, nepali_year/month, active_only=true).
    """
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        now_np = nepali_datetime.datetime.now()
        today = now_np.date()
        now_time = now_np.time()

        org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
        if not org:
            if user.organization.exists():
                org = user.organization.first()
            elif getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
                from organization.models import Organization
                org = Organization.objects.first()

        if not org:
            return Response([])

        org_settings = OrganizationSettings.objects.filter(organization=org).first()
        sync_auto_checkout_for_org(org, org_settings=org_settings, now_np=now_np)

        qs = WorkActivityLog.objects.filter(organization=org).select_related(
            'employee', 'employee__user'
        ).order_by('-date', '-start_time', '-id')

        if is_admin_user(user):
            emp_id = request.GET.get('employee')
            if emp_id:
                qs = qs.filter(employee_id=emp_id)
        else:
            employee = getattr(user, 'employee', None)
            if not employee:
                return Response([])
            qs = qs.filter(employee=employee)

        date_str = request.GET.get('date')
        if date_str:
            try:
                y, m, d = map(int, date_str.split('-'))
                qs = qs.filter(date=nepali_datetime.date(y, m, d))
            except Exception:
                pass
        else:
            ny = request.GET.get('nepali_year')
            nm = request.GET.get('nepali_month')
            if ny and nm:
                try:
                    y, m = int(ny), int(nm)
                    from calendar_app.utilities import total_days_in_month
                    days = total_days_in_month(y, m)
                    qs = qs.filter(
                        date__gte=nepali_datetime.date(y, m, 1),
                        date__lte=nepali_datetime.date(y, m, days),
                    )
                except Exception:
                    pass

        if str(request.GET.get('active_only', '')).lower() in ('1', 'true', 'yes'):
            qs = qs.filter(date=today, end_time__isnull=True)

        items = [
            serialize_work_activity(act, is_today=(act.date == today), now_time=now_time)
            for act in qs[:200]
        ]
        return Response(items, status=status.HTTP_200_OK)


class StartWorkActivityAPIView(APIView):
    """
    POST /api/attendance/activities/start/
    Starts an independent break or productive work activity for the current employee.
    Requires an open CheckInOut session today (no GPS or selfie needed).
    """
    permission_classes = [IsAuthenticated]

    def post(self, request):
        if is_admin_user(request.user):
            return Response(
                {"error": "Break and activity logging is reserved for employee staff members only."},
                status=status.HTTP_403_FORBIDDEN,
            )

        employee = getattr(request.user, 'employee', None)
        if not employee or not employee.organization:
            return Response({"error": "No employee profile linked to this account."}, status=status.HTTP_400_BAD_REQUEST)

        now_np = nepali_datetime.datetime.now()
        today = now_np.date()
        now_time = now_np.time()

        org_settings = OrganizationSettings.objects.filter(organization=employee.organization).first()
        sync_auto_checkout_for_employee(employee, org_settings=org_settings, now_np=now_np)

        # Must currently be checked in today
        has_open_checkin = CheckInOut.objects.filter(
            attendance__employee=employee,
            attendance__date=today,
            check_in__isnull=False,
            check_out__isnull=True,
        ).exists()
        if not has_open_checkin:
            return Response(
                {"error": "You must be clocked in to start a break or work activity."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # Prevent starting a second overlapping activity
        existing_active = WorkActivityLog.objects.filter(
            employee=employee, date=today, end_time__isnull=True
        ).first()
        if existing_active:
            return Response(
                {
                    "error": (
                        f"You already have an active {existing_active.category_label} "
                        f"in progress. Please tap Resume Work first."
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )

        valid_categories = {c[0] for c in WorkActivityLog.CATEGORY_CHOICES}
        category = str(request.data.get('category', '')).strip().lower()
        if category not in valid_categories:
            return Response(
                {"error": f"Invalid activity category. Choose one of: {', '.join(sorted(valid_categories))}."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        note = str(request.data.get('note', '') or '').strip()
        if category == 'other' and not note:
            return Response(
                {"error": "Please provide a brief reason/note when selecting Other."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if len(note) > 255:
            note = note[:255]

        act = WorkActivityLog.objects.create(
            organization=employee.organization,
            employee=employee,
            date=today,
            category=category,
            note=note,
            start_time=now_time,
        )

        max_daily_break = int(
            org_settings.max_daily_break_minutes
            if org_settings and org_settings.max_daily_break_minutes is not None
            else 60
        )
        today_acts = list(
            WorkActivityLog.objects.filter(employee=employee, date=today).select_related('employee__user')
        )
        summary = summarize_activities_for_day(
            today_acts, is_today=True, now_time=now_time, max_daily_break_minutes=max_daily_break
        )

        return Response(
            {
                "activity": serialize_work_activity(act, is_today=True, now_time=now_time),
                "today_break_minutes": summary["break_minutes"],
                "today_work_activity_minutes": summary["work_activity_minutes"],
                "is_high_break_today": summary["is_high_break"],
                "today_activities": summary["activities"],
            },
            status=status.HTTP_201_CREATED,
        )


class EndWorkActivityAPIView(APIView):
    """
    POST /api/attendance/activities/end/
    Ends the employee's active break/activity for today and records duration_minutes.
    """
    permission_classes = [IsAuthenticated]

    def post(self, request):
        if is_admin_user(request.user):
            return Response(
                {"error": "Break and activity logging is reserved for employee staff members only."},
                status=status.HTTP_403_FORBIDDEN,
            )

        employee = getattr(request.user, 'employee', None)
        if not employee or not employee.organization:
            return Response({"error": "No employee profile linked to this account."}, status=status.HTTP_400_BAD_REQUEST)

        now_np = nepali_datetime.datetime.now()
        today = now_np.date()
        now_time = now_np.time()

        org_settings = OrganizationSettings.objects.filter(organization=employee.organization).first()
        sync_auto_checkout_for_employee(employee, org_settings=org_settings, now_np=now_np)

        active = WorkActivityLog.objects.filter(
            employee=employee, date=today, end_time__isnull=True
        ).order_by('-id').first()
        if not active:
            return Response(
                {"error": "No active break or work activity found to end."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        active.close_at(now_time, auto_closed=False)

        max_daily_break = int(
            org_settings.max_daily_break_minutes
            if org_settings and org_settings.max_daily_break_minutes is not None
            else 60
        )
        today_acts = list(
            WorkActivityLog.objects.filter(employee=employee, date=today).select_related('employee__user')
        )
        summary = summarize_activities_for_day(
            today_acts, is_today=True, now_time=now_time, max_daily_break_minutes=max_daily_break
        )

        return Response(
            {
                "activity": serialize_work_activity(active, is_today=True, now_time=now_time),
                "today_break_minutes": summary["break_minutes"],
                "today_work_activity_minutes": summary["work_activity_minutes"],
                "is_high_break_today": summary["is_high_break"],
                "today_activities": summary["activities"],
            },
            status=status.HTTP_200_OK,
        )


# ─── Overtime Approval Request Workflow ──────────────────────────────────────


class OvertimeRequestListCreateAPIView(APIView):
    """
    GET  /api/attendance/overtime-requests/
      - Admin: lists organization's overtime requests (optional ?status=pending|approved|rejected)
      - Employee: lists own overtime requests
    POST /api/attendance/overtime-requests/
      - Employee submits a pre-approval (today/future) or post-shift claim (up to 7 days back).
    """
    permission_classes = [IsAuthenticated]

    def _get_admin_org(self, user):
        if user.organization.exists():
            return user.organization.first()
        if getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
            from organization.models import Organization
            return Organization.objects.first()
        return None

    def get(self, request):
        user = request.user
        is_admin = user.organization.exists() or getattr(user, 'is_superuser', False)
        if is_admin:
            org = self._get_admin_org(user)
            qs = OvertimeRequest.objects.select_related(
                'employee__user', 'reviewed_by', 'organization'
            )
            if org:
                qs = qs.filter(organization=org)
            status_filter = request.query_params.get('status')
            if status_filter in ('pending', 'approved', 'rejected'):
                qs = qs.filter(status=status_filter)
            org_ids = {obj.organization_id for obj in qs}
            org_settings_map = {
                s.organization_id: s
                for s in OrganizationSettings.objects.filter(organization_id__in=org_ids)
            }
            serializer = OvertimeRequestSerializer(
                qs, many=True, context={'org_settings_map': org_settings_map}
            )
            return Response(serializer.data)

        employee = getattr(user, 'employee', None)
        if not employee:
            return Response([])
        qs = OvertimeRequest.objects.filter(employee=employee).select_related(
            'employee__user', 'reviewed_by', 'organization'
        )
        org_settings_map = {}
        if employee.organization_id:
            os_obj = OrganizationSettings.objects.filter(organization_id=employee.organization_id).first()
            if os_obj:
                org_settings_map[employee.organization_id] = os_obj
        serializer = OvertimeRequestSerializer(
            qs, many=True, context={'org_settings_map': org_settings_map}
        )
        return Response(serializer.data)

    def post(self, request):
        if is_admin_user(request.user):
            return Response(
                {'error': 'Overtime requests are reserved for employee staff members only.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        employee = getattr(request.user, 'employee', None)
        if not employee or not employee.organization:
            return Response(
                {'error': 'No employee profile linked to this account.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        org = employee.organization
        org_settings = OrganizationSettings.objects.filter(organization=org).first()
        if org_settings and not getattr(org_settings, 'overtime_enabled', True):
            return Response(
                {'error': 'Overtime tracking is currently disabled by your organization.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        serializer = OvertimeRequestSerializer(
            data=request.data,
            context={'org_settings_map': {org.id: org_settings} if org_settings else {}},
        )
        serializer.is_valid(raise_exception=True)
        req_date = serializer.validated_data['requested_date']

        # Max 1 active (pending or approved) request per employee per date
        existing_active = OvertimeRequest.objects.filter(
            employee=employee,
            requested_date=req_date,
            status__in=['pending', 'approved'],
        ).first()
        if existing_active:
            return Response(
                {
                    'error': (
                        f'You already have a {existing_active.status} overtime request '
                        f'for {req_date}.'
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )

        clock_summary = compute_overtime_clock_summary(
            employee, req_date, org_settings=org_settings
        )
        req_obj = serializer.save(
            organization=org,
            employee=employee,
            actual_eligible_minutes=clock_summary['policy_eligible_minutes'],
        )

        # Notify Org Admins
        try:
            from notification.fcm import notify_user
            emp_name = (
                (employee.user.full_name or '').strip()
                if employee.user
                else f'Employee #{employee.id}'
            ) or employee.user.email
            ot_label = format_overtime_label(req_obj.requested_minutes) or f'+{req_obj.requested_minutes}m OT'
            for admin_user in org.admin_users.all():
                notify_user(
                    user=admin_user,
                    notification_type='attendance',
                    title='New Overtime Request',
                    body=f'{emp_name} requested {ot_label} for {req_date}.',
                    reference_id=req_obj.id,
                )
        except Exception:
            pass

        out = OvertimeRequestSerializer(
            req_obj,
            context={'org_settings_map': {org.id: org_settings} if org_settings else {}},
        )
        return Response(out.data, status=status.HTTP_201_CREATED)


class AdminOvertimeRequestActionAPIView(APIView):
    """
    PATCH /api/attendance/overtime-requests/<pk>/action/
    Body: { "status": "approved" | "rejected", "approved_minutes": 45 (optional), "admin_note": "..." }
    - Post-shift approval (employee already checked out on requested_date):
      writes approved_minutes directly to CheckInOut.overtime_minutes so it immediately
      displays in Attendance Logs, Analytics Chart, and CSV exports.
    - Pre-approval (employee not checked out yet):
      stores approved_minutes on OvertimeRequest; CheckOut automatically settles
      min(approved_minutes, actual_policy_eligible_OT) when they check out.
    """
    permission_classes = [IsAuthenticated]

    def patch(self, request, pk):
        user = request.user
        is_admin = user.organization.exists() or getattr(user, 'is_superuser', False)
        if not is_admin:
            return Response(
                {'error': 'Only admins can review overtime requests.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        try:
            req_obj = OvertimeRequest.objects.select_related(
                'employee__user', 'organization'
            ).get(pk=pk)
        except OvertimeRequest.DoesNotExist:
            return Response({'error': 'Overtime request not found.'}, status=status.HTTP_404_NOT_FOUND)

        if user.organization.exists() and not user.organization.filter(id=req_obj.organization_id).exists():
            return Response(
                {'error': 'You do not have permission to review this overtime request.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        if req_obj.status != 'pending':
            return Response(
                {'error': f'This overtime request has already been {req_obj.status}.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        action = (request.data.get('status') or '').strip().lower()
        if action not in ('approved', 'rejected'):
            return Response(
                {'error': 'Invalid status. Must be "approved" or "rejected".'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        admin_note = (request.data.get('admin_note') or '').strip()
        org_settings = OrganizationSettings.objects.filter(organization=req_obj.organization).first()
        clock_summary = compute_overtime_clock_summary(
            req_obj.employee, req_obj.requested_date, org_settings=org_settings
        )
        req_obj.actual_eligible_minutes = clock_summary['policy_eligible_minutes']

        if action == 'approved':
            raw_approved = request.data.get('approved_minutes', None)
            if raw_approved is None or str(raw_approved).strip() == '':
                approved_mins = int(req_obj.requested_minutes)
            else:
                try:
                    approved_mins = int(raw_approved)
                except (TypeError, ValueError):
                    return Response(
                        {'error': 'approved_minutes must be a valid integer.'},
                        status=status.HTTP_400_BAD_REQUEST,
                    )
                if approved_mins < 1 or approved_mins > 720:
                    return Response(
                        {'error': 'approved_minutes must be between 1 and 720.'},
                        status=status.HTTP_400_BAD_REQUEST,
                    )

            req_obj.status = 'approved'
            req_obj.approved_minutes = approved_mins
            req_obj.admin_note = admin_note
            req_obj.reviewed_by = user
            req_obj.save()

            # Post-shift settlement: if employee has already checked out on requested_date,
            # credit exact Admin-approved minutes immediately onto their closed CheckInOut.
            att = Attendance.objects.filter(
                employee=req_obj.employee,
                date=req_obj.requested_date,
            ).prefetch_related('check_ins_outs').first()
            if att:
                cios = sorted(list(att.check_ins_outs.all()), key=lambda c: c.id)
                closed_cios = [c for c in cios if c.check_out is not None]
                if closed_cios:
                    target_cio = closed_cios[-1]
                    for other in closed_cios[:-1]:
                        if other.overtime_minutes != 0:
                            other.overtime_minutes = 0
                            other.save(update_fields=['overtime_minutes'])
                    target_cio.overtime_minutes = approved_mins
                    target_cio.save(update_fields=['overtime_minutes'])
        else:
            req_obj.status = 'rejected'
            req_obj.approved_minutes = 0
            req_obj.admin_note = admin_note
            req_obj.reviewed_by = user
            req_obj.save()

        # Notify employee
        try:
            from notification.fcm import notify_user
            if action == 'approved':
                ot_label = format_overtime_label(req_obj.approved_minutes) or f'+{req_obj.approved_minutes}m OT'
                body = f'Your overtime request for {req_obj.requested_date} was approved ({ot_label}).'
            else:
                body = f'Your overtime request for {req_obj.requested_date} was rejected.'
                if admin_note:
                    body += f' Note: {admin_note}'
            notify_user(
                user=req_obj.employee.user,
                notification_type='attendance',
                title='Overtime Request Updated',
                body=body,
                reference_id=req_obj.id,
            )
        except Exception:
            pass

        out = OvertimeRequestSerializer(
            req_obj,
            context={'org_settings_map': {req_obj.organization_id: org_settings} if org_settings else {}},
        )
        return Response(out.data, status=status.HTTP_200_OK)


# ─── Late Arrival Request Workflow ───────────────────────────────────────────


class LateArrivalRequestListCreateAPIView(APIView):
    """
    GET  /api/attendance/late-arrival-requests/
      - Admin: lists organization's late arrival requests (optional ?status=pending|approved|rejected)
      - Employee: lists own late arrival requests
    POST /api/attendance/late-arrival-requests/
      - Employee submits advance notice (today/upcoming) or recent excuse (up to 3 days back).
    """
    permission_classes = [IsAuthenticated]

    def _get_admin_org(self, user):
        if user.organization.exists():
            return user.organization.first()
        if getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
            from organization.models import Organization
            return Organization.objects.first()
        return None

    def get(self, request):
        user = request.user
        is_admin = user.organization.exists() or getattr(user, 'is_superuser', False)
        if is_admin:
            org = self._get_admin_org(user)
            qs = LateArrivalRequest.objects.select_related(
                'employee__user', 'reviewed_by', 'organization'
            )
            if org:
                qs = qs.filter(organization=org)
            status_filter = request.query_params.get('status')
            if status_filter in ('pending', 'approved', 'rejected'):
                qs = qs.filter(status=status_filter)
            org_ids = {obj.organization_id for obj in qs}
            org_settings_map = {
                s.organization_id: s
                for s in OrganizationSettings.objects.filter(organization_id__in=org_ids)
            }
            serializer = LateArrivalRequestSerializer(
                qs, many=True, context={'org_settings_map': org_settings_map}
            )
            return Response(serializer.data)

        employee = getattr(user, 'employee', None)
        if not employee:
            return Response([])
        qs = LateArrivalRequest.objects.filter(employee=employee).select_related(
            'employee__user', 'reviewed_by', 'organization'
        )
        org_settings_map = {}
        if employee.organization_id:
            os_obj = OrganizationSettings.objects.filter(organization_id=employee.organization_id).first()
            if os_obj:
                org_settings_map[employee.organization_id] = os_obj
        serializer = LateArrivalRequestSerializer(
            qs, many=True, context={'org_settings_map': org_settings_map}
        )
        return Response(serializer.data)

    def post(self, request):
        if is_admin_user(request.user):
            return Response(
                {'error': 'Late arrival requests are reserved for employee staff members only.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        employee = getattr(request.user, 'employee', None)
        if not employee or not employee.organization:
            return Response(
                {'error': 'No employee profile linked to this account.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        org = employee.organization
        org_settings = OrganizationSettings.objects.filter(organization=org).first()
        serializer = LateArrivalRequestSerializer(
            data=request.data,
            context={'org_settings_map': {org.id: org_settings} if org_settings else {}},
        )
        serializer.is_valid(raise_exception=True)
        req_date = serializer.validated_data['requested_date']

        # Max 1 active (pending or approved) request per employee per date
        existing_active = LateArrivalRequest.objects.filter(
            employee=employee,
            requested_date=req_date,
            status__in=['pending', 'approved'],
        ).first()
        if existing_active:
            return Response(
                {
                    'error': (
                        f'You already have a {existing_active.status} late arrival request '
                        f'for {req_date}.'
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )

        req_obj = serializer.save(organization=org, employee=employee)

        # Notify Org Admins
        try:
            from notification.fcm import notify_user
            emp_name = (
                (employee.user.full_name or '').strip()
                if employee.user
                else f'Employee #{employee.id}'
            ) or employee.user.email
            exp_label = format_time_12h(req_obj.expected_arrival_time)
            for admin_user in org.admin_users.all():
                notify_user(
                    user=admin_user,
                    notification_type='attendance',
                    title='New Late Arrival Request',
                    body=f'{emp_name} requested late arrival ({exp_label}) for {req_date}.',
                    reference_id=req_obj.id,
                )
        except Exception:
            pass

        out = LateArrivalRequestSerializer(
            req_obj,
            context={'org_settings_map': {org.id: org_settings} if org_settings else {}},
        )
        return Response(out.data, status=status.HTTP_201_CREATED)


class AdminLateArrivalRequestActionAPIView(APIView):
    """
    PATCH /api/attendance/late-arrival-requests/<pk>/action/
    Body: { "status": "approved" | "rejected", "admin_note": "..." }
    """
    permission_classes = [IsAuthenticated]

    def patch(self, request, pk):
        user = request.user
        is_admin = user.organization.exists() or getattr(user, 'is_superuser', False)
        if not is_admin:
            return Response(
                {'error': 'Only admins can review late arrival requests.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        try:
            req_obj = LateArrivalRequest.objects.select_related(
                'employee__user', 'organization'
            ).get(pk=pk)
        except LateArrivalRequest.DoesNotExist:
            return Response({'error': 'Late arrival request not found.'}, status=status.HTTP_404_NOT_FOUND)

        if user.organization.exists() and not user.organization.filter(id=req_obj.organization_id).exists():
            return Response(
                {'error': 'You do not have permission to review this late arrival request.'},
                status=status.HTTP_403_FORBIDDEN,
            )

        if req_obj.status != 'pending':
            return Response(
                {'error': f'This late arrival request has already been {req_obj.status}.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        action = (request.data.get('status') or '').strip().lower()
        if action not in ('approved', 'rejected'):
            return Response(
                {'error': 'Invalid status. Must be "approved" or "rejected".'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        admin_note = (request.data.get('admin_note') or '').strip()
        req_obj.status = action
        req_obj.admin_note = admin_note
        req_obj.reviewed_by = user
        req_obj.save()

        # Notify employee
        try:
            from notification.fcm import notify_user
            exp_label = format_time_12h(req_obj.expected_arrival_time)
            if action == 'approved':
                body = f'Your late arrival request ({exp_label}) for {req_obj.requested_date} was approved.'
            else:
                body = f'Your late arrival request for {req_obj.requested_date} was rejected.'
                if admin_note:
                    body += f' Note: {admin_note}'
            notify_user(
                user=req_obj.employee.user,
                notification_type='attendance',
                title='Late Arrival Request Updated',
                body=body,
                reference_id=req_obj.id,
            )
        except Exception:
            pass

        org_settings = OrganizationSettings.objects.filter(organization=req_obj.organization).first()
        out = LateArrivalRequestSerializer(
            req_obj,
            context={'org_settings_map': {req_obj.organization_id: org_settings} if org_settings else {}},
        )
        return Response(out.data, status=status.HTTP_200_OK)





