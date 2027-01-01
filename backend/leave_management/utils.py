import logging
import threading
import nepali_datetime
from django.conf import settings
from django.core.mail import EmailMultiAlternatives
from django.template.loader import render_to_string
from django.utils.html import strip_tags
from collections import defaultdict
from django.db.models.query import QuerySet

from organization.models import Employee, Organization
from .models import LeaveRequest, LeaveBalance

logger = logging.getLogger(__name__)


def _dedupe_emails(raw_emails, exclude=None):
    """Normalize, validate, and deduplicate email addresses preserving order."""
    excluded = {e.strip().lower() for e in (exclude or []) if e and isinstance(e, str)}
    seen = set()
    result = []
    for raw in raw_emails:
        if not raw or not isinstance(raw, str):
            continue
        cleaned = raw.strip()
        lower = cleaned.lower()
        if '@' not in cleaned or lower in seen or lower in excluded:
            continue
        seen.add(lower)
        result.append(cleaned)
    return result


def get_employee_notification_emails(employee: Employee) -> list[str]:
    """Return deduplicated official, personal, and account emails for an employee."""
    if not employee:
        return []
    candidates = [
        getattr(employee, 'official_email', None),
        getattr(employee, 'personal_email', None),
        getattr(getattr(employee, 'user', None), 'email', None),
    ]
    return _dedupe_emails(candidates)


def get_org_leave_admin_emails(organization: Organization, exclude_emails=None) -> list[str]:
    """Return deduplicated emails for org admins, HR users, and superusers."""
    from authentication.models import Account

    candidates = []
    if organization:
        for admin_user in organization.admin_users.filter(is_active=True):
            candidates.append(admin_user.email)
            admin_emp = getattr(admin_user, 'employee', None)
            if admin_emp:
                candidates.append(getattr(admin_emp, 'official_email', None))

    hr_and_super = Account.objects.filter(is_active=True).filter(
        is_superuser=True
    ) | Account.objects.filter(is_active=True, is_hr=True)
    for acc in hr_and_super.distinct():
        emp = getattr(acc, 'employee', None)
        emp_org = getattr(emp, 'organization', None) if emp else None
        if organization and emp_org and emp_org.id != organization.id and not acc.is_superuser:
            continue
        candidates.append(acc.email)
        if emp:
            candidates.append(getattr(emp, 'official_email', None))

    return _dedupe_emails(candidates, exclude=exclude_emails)


def _leave_portal_url(redirect_link: str = '') -> str:
    if redirect_link:
        return redirect_link
    base = (getattr(settings, 'FRONTEND_URL', '') or '').strip()
    if not base:
        return ''
    if base.endswith('/'):
        return f'{base}#/leave'
    return f'{base}/#/leave'


def _build_leave_email_context(
    employee: Employee,
    leave_request: LeaveRequest,
    *,
    recipient_name: str,
    subject: str,
    heading: str,
    intro_text: str,
    status_label: str,
    accent_color: str,
    redirect_link: str = '',
    rejection_reason: str | None = None,
    approved_by=None,
    include_employee_name: bool = False,
) -> dict:
    org = getattr(leave_request, 'organization', None) or getattr(employee, 'organization', None)
    company_name = getattr(org, 'name', None) or str(org) if org else 'OmWay EMS'
    leave_type_name = getattr(getattr(leave_request, 'type', None), 'name', None) or 'Leave'
    paid_label = 'Paid' if getattr(leave_request, 'is_paid', True) else 'Unpaid'
    no_days = getattr(leave_request, 'no_days', None)
    if no_days is None:
        no_days = getattr(leave_request, 'no_of_days', 1)
    if getattr(leave_request, 'is_half_day', False):
        period = getattr(leave_request, 'half_day_period', None) or 'Half Day'
        duration_label = f'0.5 day ({period})'
    else:
        day_word = 'day' if float(no_days) == 1.0 else 'days'
        duration_label = f'{no_days:g} {day_word}' if isinstance(no_days, (int, float)) else f'{no_days} {day_word}'

    emp_full_name = ''
    if employee:
        emp_user = getattr(employee, 'user', None)
        emp_full_name = getattr(emp_user, 'full_name', None) or str(employee)

    approved_by_name = ''
    if approved_by:
        approved_by_name = getattr(approved_by, 'full_name', None) or getattr(approved_by, 'email', '')

    return {
        'company_name': company_name,
        'receipent_name': recipient_name,
        'subject': subject,
        'heading': heading,
        'intro_text': intro_text,
        'status_label': status_label,
        'accent_color': accent_color,
        'leave_request': leave_request,
        'leave_subject': getattr(leave_request, 'subject', '') or '',
        'leave_type_name': leave_type_name,
        'paid_label': paid_label,
        'duration_label': duration_label,
        'leave_reason': getattr(leave_request, 'reason_for_leave', '') or '',
        'rejection_reason': rejection_reason or '',
        'approved_by_name': approved_by_name,
        'employee_name': emp_full_name if include_employee_name else '',
        'redirect_link': _leave_portal_url(redirect_link),
    }


def _dispatch_leave_email(subject: str, context: dict, recipient_list: list[str]) -> None:
    """Send leave email safely without ever blocking or breaking API requests."""
    if not recipient_list:
        return

    backend = getattr(settings, 'EMAIL_BACKEND', '')
    is_test_backend = (
        backend == 'django.core.mail.backends.locmem.EmailBackend'
        or getattr(settings, 'LEAVE_EMAIL_SYNC', False)
    )
    if (
        not is_test_backend
        and backend == 'django.core.mail.backends.smtp.EmailBackend'
        and not getattr(settings, 'EMAIL_HOST_USER', '')
    ):
        logger.debug('Skipping leave email "%s": EMAIL_HOST_USER is not configured.', subject)
        return

    from_email = getattr(settings, 'DEFAULT_FROM_EMAIL', 'noreply@ems.local')
    html_message = render_to_string(
        'email_templates/leave_request_email_template.html',
        context,
    )
    plain_message = strip_tags(html_message)

    def _send():
        try:
            email = EmailMultiAlternatives(
                subject,
                plain_message,
                from_email,
                recipient_list,
            )
            email.attach_alternative(html_message, 'text/html')
            email.send(fail_silently=False)
        except Exception as exc:
            logger.warning('Failed to send leave email "%s" to %s: %s', subject, recipient_list, exc)

    if is_test_backend:
        _send()
    else:
        threading.Thread(target=_send, daemon=True).start()


def send_leave_admin_notification_email(employee: Employee, leave_request: LeaveRequest, redirect_link: str = ''):
    """Notify organization admins and HR when an employee submits a leave request."""
    if not employee:
        return
    org = getattr(leave_request, 'organization', None) or getattr(employee, 'organization', None)
    emp_emails = get_employee_notification_emails(employee)
    admin_recipients = get_org_leave_admin_emails(org, exclude_emails=emp_emails)
    if not admin_recipients:
        return

    emp_user = getattr(employee, 'user', None)
    emp_name = getattr(emp_user, 'full_name', None) or str(employee)
    subject = f'New Leave Request from {emp_name}'
    ctx = _build_leave_email_context(
        employee,
        leave_request,
        recipient_name='Admin / HR Team',
        subject=subject,
        heading='New Leave Request Submitted',
        intro_text=f'{emp_name} has submitted a new leave request awaiting your review.',
        status_label='Pending Review',
        accent_color='#4f46e5',
        redirect_link=redirect_link,
        include_employee_name=True,
    )
    _dispatch_leave_email(subject, ctx, admin_recipients)


def send_leave_email(employee: Employee, leave_request: LeaveRequest, redirect_link: str = ''):
    """Send submission confirmation to employee's official & personal emails, plus notify admins/HR."""
    if not employee:
        return
    recipient_list = get_employee_notification_emails(employee)
    emp_user = getattr(employee, 'user', None)
    first_name = getattr(emp_user, 'first_name', None) or str(employee)
    subject = 'Your leave request has been submitted'
    ctx = _build_leave_email_context(
        employee,
        leave_request,
        recipient_name=first_name,
        subject=subject,
        heading='Leave Request Submitted',
        intro_text='Your leave request has been received and sent to your administrator / HR team for review.',
        status_label='Pending Approval',
        accent_color='#4f46e5',
        redirect_link=redirect_link,
    )
    _dispatch_leave_email(subject, ctx, recipient_list)
    send_leave_admin_notification_email(employee, leave_request, redirect_link=redirect_link)


def send_leave_initial_approval_email(
    employee: Employee,
    leave_request: LeaveRequest,
    redirect_link: str = '',
    approved_by=None,
):
    """Send initial approval update (Sick Leave 2-tier flow) to employee's official & personal emails."""
    if not employee:
        return
    recipient_list = get_employee_notification_emails(employee)
    emp_user = getattr(employee, 'user', None)
    first_name = getattr(emp_user, 'first_name', None) or str(employee)
    subject = 'Your leave request received initial approval'
    ctx = _build_leave_email_context(
        employee,
        leave_request,
        recipient_name=first_name,
        subject=subject,
        heading='Leave Request Initially Approved',
        intro_text='Your sick leave request has received initial approval and is awaiting final confirmation.',
        status_label='Initially Approved (Awaiting Final Approval)',
        accent_color='#d97706',
        redirect_link=redirect_link,
        approved_by=approved_by,
    )
    _dispatch_leave_email(subject, ctx, recipient_list)


def send_leave_approval_email(
    employee: Employee,
    leave_request: LeaveRequest,
    redirect_link: str = '',
    approved_by=None,
):
    """Send final approval confirmation to employee's official & personal emails."""
    if not employee:
        return
    recipient_list = get_employee_notification_emails(employee)
    emp_user = getattr(employee, 'user', None)
    first_name = getattr(emp_user, 'first_name', None) or str(employee)
    subject = 'Your leave request has been approved'
    ctx = _build_leave_email_context(
        employee,
        leave_request,
        recipient_name=first_name,
        subject=subject,
        heading='Leave Request Approved',
        intro_text='Good news! Your leave request has been approved.',
        status_label='Approved',
        accent_color='#059669',
        redirect_link=redirect_link,
        approved_by=approved_by,
    )
    _dispatch_leave_email(subject, ctx, recipient_list)


def send_leave_declined_email(
    employee: Employee,
    leave_request: LeaveRequest,
    redirect_link: str = '',
    rejection_reason: str | None = None,
):
    """Send rejection notice (with reason) to employee's official & personal emails."""
    if not employee:
        return
    recipient_list = get_employee_notification_emails(employee)
    emp_user = getattr(employee, 'user', None)
    first_name = getattr(emp_user, 'first_name', None) or str(employee)
    reason = rejection_reason or getattr(leave_request, 'rejection_reason', None) or ''
    subject = 'Your leave request has been declined'
    ctx = _build_leave_email_context(
        employee,
        leave_request,
        recipient_name=first_name,
        subject=subject,
        heading='Leave Request Declined',
        intro_text='Your leave request was reviewed and could not be approved at this time.',
        status_label='Declined',
        accent_color='#dc2626',
        redirect_link=redirect_link,
        rejection_reason=reason,
    )
    _dispatch_leave_email(subject, ctx, recipient_list)


def get_years_till_current(start_year: int) -> list:
    current_year = nepali_datetime.datetime.today().year
    return list(range(start_year, current_year + 1))


def get_leave_balance_by_employee(organization):
    # Filter LeaveBalance entries by organization ID
    leave_balances = LeaveBalance.objects.filter(
        organization=organization)

    # Group results by employee
    leave_balance_by_employee = defaultdict(list)
    for leave_balance in leave_balances:
        leave_balance_by_employee[leave_balance.employee].append(leave_balance)

    # Transform to a list of dictionaries with sorted leave balances
    result = [
        {
            "employee": employee,
            "leave_balances": sorted(leave_balances, key=lambda lb: lb.leave_type.name)[0:2]
        }
        for employee, leave_balances in leave_balance_by_employee.items()
    ]

    return result


def get_employees_on_leave(organization: Organization, year: int | None = None, month: int | None = None, day: int | None = None) -> QuerySet[LeaveRequest]:
    if year and month and day:
        date = nepali_datetime.date(year=year, month=month, day=day)
    else:
        date = nepali_datetime.date.today()
    leave_requests = LeaveRequest.objects.filter(organization=organization)
    filtered_leave_requests = [
        leave_request.id for leave_request in leave_requests if leave_request.from_date <= date and leave_request.till_date >= date]

    filtered_qs = leave_requests.filter(id__in=filtered_leave_requests)
    return filtered_qs


def get_employee_leave_days(employee: Employee, year: int | None = None, month: int | None = None) -> float:
    today = nepali_datetime.date.today()
    year = today.year if year is None else year
    month = today.month if month is None else month

    no_of_days = 0.0

    leave_requests = LeaveRequest.objects.filter(
        employee=employee, is_approved=True)

    for request in leave_requests:
        ref_date = request.from_date or request.created_at
        if ref_date and ref_date.year == year and ref_date.month == month:
            no_of_days += request.no_days

    return no_of_days


def ensure_default_leave_types_and_settings(organization):
    """
    Ensures Casual Leave (default 12 days) and Sick Leave (default 8 days) exist for the organization,
    and ensures LeaveSetting exists. Preserves any custom non-zero quota already configured.
    """
    from .models import LeaveType, LeaveSetting, LeaveBalance
    if not organization:
        return
    
    LeaveSetting.objects.get_or_create(
        organization=organization,
        defaults={
            'paid_leave_during_provision': False,
            'allow_intern_leave': True,
        }
    )
    
    # Casual Leave (default 12 days annually)
    casual_type = LeaveType.objects.filter(
        organization=organization,
        is_casual_leave=True
    ).first()
    if not casual_type:
        casual_type = LeaveType.objects.filter(
            organization=organization,
            name__iexact='Casual Leave'
        ).first()
    if not casual_type:
        casual_type = LeaveType.objects.create(
            organization=organization,
            name='Casual Leave',
            quota=12,
            is_casual_leave=True,
            is_sick_leave=False,
        )
    else:
        update_fields = []
        if not casual_type.quota or casual_type.quota <= 0:
            casual_type.quota = 12
            update_fields.append('quota')
        if not casual_type.is_casual_leave:
            casual_type.is_casual_leave = True
            update_fields.append('is_casual_leave')
        if update_fields:
            casual_type.save(update_fields=update_fields)

    # Sick Leave (default 8 days annually)
    sick_type = LeaveType.objects.filter(
        organization=organization,
        is_sick_leave=True
    ).first()
    if not sick_type:
        sick_type = LeaveType.objects.filter(
            organization=organization,
            name__iexact='Sick Leave'
        ).first()
    if not sick_type:
        sick_type = LeaveType.objects.create(
            organization=organization,
            name='Sick Leave',
            quota=8,
            is_sick_leave=True,
            is_casual_leave=False,
        )
    else:
        update_fields = []
        if not sick_type.quota or sick_type.quota <= 0:
            sick_type.quota = 8
            update_fields.append('quota')
        if not sick_type.is_sick_leave:
            sick_type.is_sick_leave = True
            update_fields.append('is_sick_leave')
        if update_fields:
            sick_type.save(update_fields=update_fields)

    # Clean up legacy LeaveTypes (such as old 'Paid Leave' and 'Unpaid Leave' rows)
    legacy_types = LeaveType.objects.filter(
        organization=organization
    ).exclude(
        id__in=[casual_type.id, sick_type.id]
    )
    for lt in legacy_types:
        LeaveRequest.objects.filter(type=lt).update(type=casual_type)
        LeaveBalance.objects.filter(leave_type=lt).delete()
    legacy_types.delete()

    # Ensure LeaveBalances exist for all employees in org (without overwriting existing custom quotas)
    for emp in organization.employees:
        LeaveBalance.objects.get_or_create(
            organization=organization,
            employee=emp,
            leave_type=casual_type,
            defaults={'quota': casual_type.quota or 12, 'leaves_taken': 0.0}
        )
        LeaveBalance.objects.get_or_create(
            organization=organization,
            employee=emp,
            leave_type=sick_type,
            defaults={'quota': sick_type.quota or 8, 'leaves_taken': 0.0}
        )


def get_employee_leave_breakdown(employee: Employee, year: int | None = None, month: int | None = None):
    """
    Calculates detailed leave breakdown for Casual & Sick leaves with monthly accumulation,
    carry-forward, and multi-metric staff quota tracking.
    """
    from .models import LeaveType, LeaveBalance
    today = nepali_datetime.date.today()
    resolved_year: int = today.year if (year is None or year == 0) else year
    resolved_month: int = today.month if (month is None or month == 0) else month
    year = resolved_year
    month = resolved_month

    organization = employee.organization
    if organization:
        ensure_default_leave_types_and_settings(organization)

    def _get_year(d):
        if not d:
            return None
        if hasattr(d, 'year'):
            return d.year
        try:
            return int(str(d).split('-')[0])
        except Exception:
            return None

    # Determine employee joining date in Nepali calendar (BS)
    joined_year = None
    joined_month = None
    joined_day = None

    if getattr(employee, 'date_of_joining', None):
        doj = employee.date_of_joining
        try:
            if hasattr(doj, 'year'):
                joined_year = doj.year
                joined_month = doj.month
                joined_day = doj.day
            else:
                parts = str(doj).split('-')
                joined_year = int(parts[0])
                joined_month = int(parts[1])
                joined_day = int(parts[2]) if len(parts) > 2 else 1
        except Exception:
            pass

    if not joined_year:
        date_joined_dt = None
        if hasattr(employee, 'user') and employee.user and getattr(employee.user, 'date_joined', None):
            date_joined_dt = employee.user.date_joined
        elif hasattr(employee, 'created_at') and getattr(employee, 'created_at', None):
            date_joined_dt = employee.created_at

        if date_joined_dt:
            try:
                if hasattr(date_joined_dt, 'date'):
                    greg_date = date_joined_dt.date()
                else:
                    greg_date = date_joined_dt
                bs_date = nepali_datetime.date.from_datetime_date(greg_date)
                joined_year = bs_date.year
                joined_month = bs_date.month
                joined_day = bs_date.day
            except Exception:
                pass

    # Get all approved leave requests for this employee in this year
    all_approved = LeaveRequest.objects.filter(
        employee=employee,
        is_approved=True,
        is_reviewed=True,
    )
    year_approved = [lr for lr in all_approved if _get_year(lr.from_date) == year]

    leave_types = LeaveType.objects.filter(
        organization=organization,
        name__in=['Casual Leave', 'Sick Leave']
    ).order_by('id') if organization else LeaveType.objects.filter(
        name__in=['Casual Leave', 'Sick Leave']
    ).order_by('id')

    # If no leave types yet, fallback
    if not leave_types.exists() and organization:
        ensure_default_leave_types_and_settings(organization)
        leave_types = LeaveType.objects.filter(organization=organization, name__in=['Casual Leave', 'Sick Leave']).order_by('id')

    from calendar_app.utilities import total_days_in_month

    breakdown = []
    for lt in leave_types:
        is_casual = lt.is_casual_leave or (lt.name and 'casual' in lt.name.lower())
        is_sick = lt.is_sick_leave or (lt.name and 'sick' in lt.name.lower())

        default_type_quota = int(lt.quota or (12 if is_casual else (8 if is_sick else 0)))

        # Get or create the employee's LeaveBalance first so any custom per-employee quota
        # set by Admin via LeaveBalanceUpdateAPIView is preserved instead of overwritten!
        lb, _ = LeaveBalance.objects.get_or_create(
            employee=employee,
            leave_type=lt,
            defaults={'organization': organization, 'quota': default_type_quota, 'leaves_taken': 0.0}
        )

        # Use employee's custom lb.quota if set (fall back to default_type_quota only if None)
        configured_quota = float(lb.quota if lb.quota is not None else default_type_quota)
        full_annual_quota = configured_quota
        monthly_rate = full_annual_quota / 12.0

        # --- Tenure-based Pro-rata Calculation ---
        if joined_year and joined_month and joined_year == year:
            # Employee joined during this fiscal year
            dim = total_days_in_month(joined_year, joined_month)
            if not dim or dim <= 0:
                dim = 30
            
            # Exact fractional month worked in the joining month
            joining_month_fraction = max(0.0, min(1.0, (dim - (joined_day or 1) + 1) / float(dim)))
            
            # Prorated Annual Quota for remaining fiscal year (from joined_month to 12)
            remaining_months = max(0.0, (12 - joined_month) + joining_month_fraction)
            annual_quota = round(monthly_rate * remaining_months, 2)
            
            # Accrued to requested month:
            if month < joined_month:
                accrued_to_date = 0.0
            elif month == joined_month:
                accrued_to_date = round(monthly_rate * joining_month_fraction, 2)
            else:
                completed_months_after_joining = (month - joined_month)
                active_tenure_months = completed_months_after_joining + joining_month_fraction
                accrued_to_date = min(annual_quota, round(monthly_rate * active_tenure_months, 2))
        elif joined_year and joined_year > year:
            # Employee joined in a future year -> 0 quota for this year
            annual_quota = 0.0
            accrued_to_date = 0.0
        else:
            # Employee joined in prior year -> standard full annual quota and month accrual
            annual_quota = full_annual_quota
            accrued_to_date = min(annual_quota, round(monthly_rate * month, 2))

        # Filter requests for this leave type
        type_reqs = [
            lr for lr in year_approved
            if lr.type_id == lt.id or (lr.type is None and ((is_casual and lr.is_paid) or (is_sick and lr.is_paid)))
        ]

        paid_taken = float(sum(lr.no_days for lr in type_reqs if lr.is_paid))
        unpaid_taken = float(sum(lr.no_days for lr in type_reqs if not lr.is_paid))
        half_day_reqs = [lr for lr in type_reqs if lr.is_half_day]
        half_day_count = len(half_day_reqs)
        half_day_days = float(sum(lr.no_days for lr in half_day_reqs))

        available_this_month = max(0.0, round(accrued_to_date - paid_taken, 2))
        remaining_annual = max(0.0, round(annual_quota - paid_taken, 2))

        # Only sync leaves_taken on LeaveBalance — NEVER overwrite lb.quota!
        if lb.leaves_taken != paid_taken:
            lb.leaves_taken = paid_taken
            lb.save(update_fields=['leaves_taken'])

        breakdown.append({
            'id': lb.id,
            'leave_type': {
                'id': lt.id,
                'name': lt.name,
                'quota': round(annual_quota),
                'base_quota': round(configured_quota),
                'is_sick_leave': lt.is_sick_leave,
                'is_casual_leave': lt.is_casual_leave,
            },
            'is_casual_leave': is_casual,
            'is_sick_leave': is_sick,
            'annual_quota': annual_quota,
            'base_quota': round(configured_quota),
            'quota': round(annual_quota),
            'accrued_to_date': accrued_to_date,
            'available_this_month': available_this_month,
            'leaves_taken': paid_taken,
            'paid_taken': paid_taken,
            'unpaid_taken': unpaid_taken,
            'half_day_count': half_day_count,
            'half_day_days': half_day_days,
            'remaining_annual': remaining_annual,
            'is_prorated': (joined_year == year),
        })

    return breakdown


def get_employee_leave_request(employee: Employee, year: int | None = None, month: int | None = None) -> QuerySet[LeaveRequest]:
    today = nepali_datetime.date.today()
    year = today.year if year is None else year
    month = today.month if month is None else month

    leave_requests = LeaveRequest.objects.filter(
        employee=employee, is_approved=True)
    leave_request_ids = []
    for request in leave_requests:
        ref_date = request.from_date or request.created_at
        if ref_date and ref_date.year == year and ref_date.month == month:
            leave_request_ids.append(request.id)
    return LeaveRequest.objects.filter(id__in=leave_request_ids)

