import nepali_datetime
import datetime as dt
from django.utils import timezone
from django.db import models
from rest_framework import status, serializers
from rest_framework import generics
from rest_framework.views import APIView
from rest_framework.parsers import MultiPartParser, FormParser, JSONParser
from rest_framework.exceptions import NotFound
from rest_framework.response import Response
from rest_framework.permissions import IsAuthenticated

from leave_management.models import LeaveBalance, LeaveRequest, LeaveType, LeaveSetting
from leave_management.utils import (
    ensure_default_leave_types_and_settings,
    get_employee_leave_breakdown,
    send_leave_email,
    send_leave_initial_approval_email,
    send_leave_approval_email,
    send_leave_declined_email,
)
from .serializers import (
    EmployeeLeaveBalanceSerializer,
    LeaveRequestSerializer,
    LeaveTypeSerializer,
    LeaveBalanceSerializer,
    LeaveSettingSerializer,
)
from organization.models import Employee


def resolve_org(user):
    """Organisation an admin-facing leave view operates on.

    Order: the user's own Employee row, then Organization.admin_users, then -- for
    superusers and HR, who in production have neither (the admin account is a
    superuser with no Employee row and admin_users is empty) -- the first
    organisation. Anyone else resolves to None and the caller returns nothing.
    """
    employee = getattr(user, 'employee', None)
    if employee is not None and getattr(employee, 'organization', None):
        return employee.organization
    if user.organization.exists():
        return user.organization.first()
    if getattr(user, 'is_superuser', False) or getattr(user, 'is_hr', False):
        from organization.models import Organization
        return Organization.objects.first()
    return None


def _is_leave_admin(user):
    if not user or not user.is_authenticated:
        return False
    if (
        user.is_superuser
        or user.is_staff
        or getattr(user, 'is_hr', False)
        or getattr(user, 'role', '') in ('admin', 'org_admin', 'hr', 'super_admin')
        or user.organization.exists()
    ):
        return True
    emp = getattr(user, 'employee', None)
    if emp and (getattr(emp, 'canManage', False) or emp.is_company_admin()):
        return True
    return False


class LeaveSettingAPIView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        org = None
        if user.organization.exists():
            org = user.organization.first()
        elif hasattr(user, 'employee') and user.employee.organization:
            org = user.employee.organization
        if not org:
            from organization.models import Organization
            org = Organization.objects.first()

        setting, _ = LeaveSetting.objects.get_or_create(
            organization=org,
            defaults={
                'paid_leave_during_provision': False,
                'allow_intern_leave': True,
            }
        )
        return Response(LeaveSettingSerializer(setting).data, status=status.HTTP_200_OK)

    def patch(self, request):
        user = request.user
        if not _is_leave_admin(user):
            return Response(
                {'error': 'Only administrators and HR can modify organization leave policies.'},
                status=status.HTTP_403_FORBIDDEN,
            )
        org = None
        if user.organization.exists():
            org = user.organization.first()
        elif hasattr(user, 'employee') and user.employee.organization:
            org = user.employee.organization
        if not org:
            from organization.models import Organization
            org = Organization.objects.first()

        setting, _ = LeaveSetting.objects.get_or_create(
            organization=org,
            defaults={
                'paid_leave_during_provision': False,
                'allow_intern_leave': True,
            }
        )
        serializer = LeaveSettingSerializer(setting, data=request.data, partial=True)
        serializer.is_valid(raise_exception=True)
        serializer.save()
        return Response(serializer.data, status=status.HTTP_200_OK)


class LeaveTypeListCreateAPIView(generics.ListCreateAPIView):
    serializer_class = LeaveTypeSerializer
    permission_classes = [IsAuthenticated]

    def get_queryset(self):
        user = self.request.user
        org = None
        if user.organization.exists():
            org = user.organization.first()
        elif hasattr(user, 'employee') and user.employee.organization:
            org = user.employee.organization

        if org:
            ensure_default_leave_types_and_settings(org)
            return LeaveType.objects.filter(
                models.Q(organization=org) | models.Q(organization__isnull=True),
                name__in=['Casual Leave', 'Sick Leave']
            ).order_by('id')
        return LeaveType.objects.filter(name__in=['Casual Leave', 'Sick Leave']).order_by('id')

    def perform_create(self, serializer):
        user = self.request.user
        org = None
        if user.organization.exists():
            org = user.organization.first()
        elif hasattr(user, 'employee'):
            org = user.employee.organization
        serializer.save(organization=org)


class RetrieveLeaveRequestApiView(generics.RetrieveAPIView):
    model = LeaveRequest
    serializer_class = LeaveRequestSerializer
    lookup_field = 'id'

    def get_object(self):
        try:
            obj = LeaveRequest.objects.get(id=self.kwargs[self.lookup_field])
        except LeaveRequest.DoesNotExist:
            raise NotFound(
                f"LeaveRequest with id={self.kwargs[self.lookup_field]} not found.")
        return obj


class UpdateLeaveRequestApiView(generics.RetrieveUpdateDestroyAPIView):
    queryset = LeaveRequest.objects.all()
    serializer_class = LeaveRequestSerializer
    permission_classes = [IsAuthenticated]
    parser_classes = (MultiPartParser, FormParser, JSONParser)

    def patch(self, request, *args, **kwargs):
        instance = self.get_object()
        data = request.data

        action = data.get('action')
        is_initial_approved = data.get('is_initial_approved')
        is_approved = data.get('is_approved')
        is_reviewed = data.get('is_reviewed')
        rejection_reason = data.get('rejection_reason')

        # Approving or rejecting is an administrative act. Without this gate any
        # authenticated employee could PATCH {"action": "final_approve"} onto
        # their own request. Document upload and the plain partial update below
        # remain available to the requesting employee.
        is_decision = (
            action in ('initial_approve', 'final_approve', 'reject')
            or is_initial_approved is True
            or is_approved is True
            or is_reviewed is True
        )
        if is_decision:
            user = request.user
            is_admin = (
                user.is_superuser
                or user.is_staff
                or getattr(user, 'is_hr', False)
                or getattr(user, 'role', '') in ('admin', 'org_admin', 'hr', 'super_admin')
                or user.organization.exists()
            )
            if not is_admin:
                return Response({'error': 'Only administrators and HR can approve or reject leave requests.'}, status=status.HTTP_403_FORBIDDEN)
            # Scope the decision to the acting admin's own organization.
            if not user.is_superuser:
                admin_org_ids = set(user.organization.values_list('id', flat=True))
                if hasattr(user, 'employee') and getattr(user.employee, 'organization_id', None):
                    admin_org_ids.add(user.employee.organization_id)
                if instance.organization_id and admin_org_ids and instance.organization_id not in admin_org_ids:
                    return Response({'error': 'This leave request belongs to another organization.'}, status=status.HTTP_403_FORBIDDEN)

        was_initial = bool(instance.is_initial_approved)
        was_approved = bool(instance.is_approved)
        was_rejected = bool(instance.is_reviewed and not instance.is_approved)

        # 1. Initial Approval (for Sick Leave 2-tier approval)
        if action == 'initial_approve' or is_initial_approved is True:
            instance.is_initial_approved = True
            instance.initial_approved_by = request.user
            instance.initial_approved_at = timezone.now()
            instance.save(update_fields=['is_initial_approved', 'initial_approved_by', 'initial_approved_at'])
            if not was_initial and instance.employee:
                send_leave_initial_approval_email(
                    instance.employee,
                    instance,
                    approved_by=request.user,
                )
            return Response(LeaveRequestSerializer(instance, context={'request': request}).data, status=status.HTTP_200_OK)

        # 2. Final Approval
        if action == 'final_approve' or (is_approved is True and (action != 'reject')):
            instance.is_approved = True
            instance.is_reviewed = True
            instance.is_initial_approved = True
            if not instance.initial_approved_by:
                instance.initial_approved_by = request.user
                instance.initial_approved_at = timezone.now()
            instance.rejection_reason = None
            instance.save(update_fields=['is_approved', 'is_reviewed', 'is_initial_approved', 'initial_approved_by', 'initial_approved_at', 'rejection_reason'])
            if not was_approved and instance.employee:
                send_leave_approval_email(
                    instance.employee,
                    instance,
                    approved_by=request.user,
                )
            return Response(LeaveRequestSerializer(instance, context={'request': request}).data, status=status.HTTP_200_OK)

        # 3. Rejection
        if action == 'reject' or (is_reviewed is True and (is_approved is False or is_approved == 'false')):
            reason_str = str(rejection_reason or '').strip()
            if not reason_str:
                reason_str = 'Rejected by administrator'
            instance.is_approved = False
            instance.is_reviewed = True
            instance.rejection_reason = reason_str
            instance.save(update_fields=['is_approved', 'is_reviewed', 'rejection_reason'])
            if not was_rejected and instance.employee:
                send_leave_declined_email(
                    instance.employee,
                    instance,
                    rejection_reason=reason_str,
                )
            return Response(LeaveRequestSerializer(instance, context={'request': request}).data, status=status.HTTP_200_OK)
        # 4. Upload / Update Supporting Document
        if 'document' in request.FILES:
            instance.document = request.FILES['document']
            instance.save(update_fields=['document'])
            return Response(LeaveRequestSerializer(instance, context={'request': request}).data, status=status.HTTP_200_OK)

        # Standard partial update fallback
        return super().partial_update(request, *args, **kwargs)



class EmployeeLeaveCountDetailAPIView(APIView):
    def get(self, request, employee_id, format=None):
        try:
            employee = Employee.objects.get(id=employee_id)
        except:
            return Response({'message': 'Employee not found'}, status=status.HTTP_404_NOT_FOUND)

        from django.db.models import Sum
        ny = request.GET.get('nepali_year')
        current_year = int(ny) if ny else nepali_datetime.datetime.today().year

        all_approved_leave_requests = LeaveRequest.objects.filter(
            employee=employee, is_approved=True, is_reviewed=True
        )

        total_no_of_leaves = sum(
            lr.no_days
            for lr in all_approved_leave_requests
            if getattr(lr.from_date or lr.created_at, 'year', None) == current_year
        )

        leave_types = LeaveType.objects.filter(organization=employee.organization)
        no_of_allowed_leaves = leave_types.aggregate(Sum('quota'))['quota__sum'] or 0

        remaining_leaves = no_of_allowed_leaves - total_no_of_leaves
        if remaining_leaves <= 0:
            remaining_leaves = 0

        data = {
            'no_of_leaves_taken': total_no_of_leaves,
            'remaining_leaves': remaining_leaves,
        }

        return Response(data, status=status.HTTP_200_OK)


class LeaveTypeRetrieveAPIView(generics.RetrieveUpdateDestroyAPIView):
    model = LeaveType
    serializer_class = LeaveTypeSerializer
    permission_classes = [IsAuthenticated]
    lookup_field = 'id'

    def get_object(self):
        try:
            obj = LeaveType.objects.get(id=self.kwargs[self.lookup_field])
        except LeaveType.DoesNotExist:
            raise NotFound("Leave type not found.")
        return obj


class LeaveQuotaRetrieveAPIView(APIView):
    """Returns leave balances for any employee with monthly accrual breakdown."""
    permission_classes = [IsAuthenticated]

    def get(self, request, employee_id):
        try:
            employee = Employee.objects.get(id=employee_id)
        except Employee.DoesNotExist:
            return Response({"error": "Employee does not exist"}, status=status.HTTP_404_NOT_FOUND)

        today = nepali_datetime.date.today()
        ny = int(request.GET.get('nepali_year', today.year))
        nm = int(request.GET.get('nepali_month', today.month))

        breakdown = get_employee_leave_breakdown(employee, year=ny, month=nm)

        from organization.api.serializers import EmployeeSerializer
        return Response(
            {
                "employee": EmployeeSerializer(employee).data,
                "leave_balances": breakdown,
            },
            status=status.HTTP_200_OK,
        )


class LeaveBalanceUpdateAPIView(APIView):
    """Admin: update quota for a specific LeaveBalance record."""
    permission_classes = [IsAuthenticated]

    def patch(self, request, pk):
        if not _is_leave_admin(request.user):
            return Response(
                {'error': 'Only administrators and HR can adjust employee leave quotas.'},
                status=status.HTTP_403_FORBIDDEN,
            )
        try:
            lb = LeaveBalance.objects.select_related('employee', 'organization').get(pk=pk)
        except LeaveBalance.DoesNotExist:
            return Response({'error': 'Not found'}, status=status.HTTP_404_NOT_FOUND)

        admin_org = resolve_org(request.user)
        lb_org = lb.organization or (getattr(lb.employee, 'organization', None) if lb.employee else None)
        if admin_org and lb_org and admin_org.id != lb_org.id and not request.user.is_superuser:
            return Response({'error': 'This leave balance belongs to another organization.'}, status=status.HTTP_403_FORBIDDEN)

        quota = request.data.get('quota')
        if quota is None:
            return Response({'error': 'quota is required'}, status=status.HTTP_400_BAD_REQUEST)
        try:
            quota_int = int(float(quota))
        except (ValueError, TypeError):
            return Response({'error': 'quota must be a valid number'}, status=status.HTTP_400_BAD_REQUEST)
        if quota_int < 0:
            return Response({'error': 'quota cannot be negative'}, status=status.HTTP_400_BAD_REQUEST)

        lb.quota = quota_int
        lb.save(update_fields=['quota'])
        return Response(LeaveBalanceSerializer(lb, context={'request': request}).data, status=status.HTTP_200_OK)


class AllEmployeeLeaveSummaryView(APIView):
    """Admin: returns a summary of all employees' leave balances with monthly accumulation."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user
        if not _is_leave_admin(user):
            return Response(
                {'error': 'Only administrators and HR can view organization-wide leave summaries.'},
                status=status.HTTP_403_FORBIDDEN,
            )
        org = resolve_org(user)
        if not org:
            return Response([], status=status.HTTP_200_OK)

        today = nepali_datetime.date.today()
        ny = int(request.GET.get('nepali_year', today.year))
        nm = int(request.GET.get('nepali_month', today.month))

        employees = org.employees.select_related('user')
        result = []
        for emp in employees:
            breakdown = get_employee_leave_breakdown(emp, year=ny, month=nm)
            result.append({
                'employee_id': emp.id,
                'employee_name': emp.user.full_name if emp.user else str(emp),
                'employee_type': emp.employee_type,
                'is_in_provision': getattr(emp, 'is_in_provision', False),
                'balances': breakdown,
            })
        return Response(result, status=status.HTTP_200_OK)


class LeaveRequestListCreateAPIView(generics.ListCreateAPIView):
    model = LeaveRequest
    serializer_class = LeaveRequestSerializer
    permission_classes = [IsAuthenticated]
    parser_classes = (MultiPartParser, FormParser, JSONParser)
    nepali_date_filter_field = False

    def get_queryset(self):
        user = self.request.user
        
        is_admin = False
        org = None
        if user.organization.exists():
            is_admin = True
            org = user.organization.first()
        elif getattr(user, 'is_hr', False) or user.is_superuser:
            is_admin = True
            org = getattr(user.employee, 'organization', None) if hasattr(user, 'employee') else None
            if not org:
                from organization.models import Organization
                org = Organization.objects.first()

        try:
            employee = user.employee
            if not org:
                org = employee.organization
        except Exception:
            employee = None
            
        if not org:
            return LeaveRequest.objects.none()

        employeeId = self.request.GET.get('employee', None)
        qs = LeaveRequest.objects.none()
        
        if employeeId:
            try:
                emp = Employee.objects.get(id=employeeId, post__department__organization=org)
                qs = LeaveRequest.objects.filter(organization=org, employee=emp).select_related('type', 'employee__user', 'initial_approved_by').order_by('-id')
            except Employee.DoesNotExist:
                qs = LeaveRequest.objects.none()
        elif is_admin or user.is_superuser:
            qs = LeaveRequest.objects.filter(organization=org).select_related('type', 'employee__user', 'initial_approved_by').order_by('-id')
        elif employee:
            qs = LeaveRequest.objects.filter(organization=org, employee=employee).select_related('type', 'employee__user', 'initial_approved_by').order_by('-id')

        start_date_str = self.request.GET.get('start_date')
        end_date_str = self.request.GET.get('end_date')
        if start_date_str and end_date_str:
            try:
                sy, sm, sd = map(int, start_date_str.split('-'))
                ey, em, ed = map(int, end_date_str.split('-'))
                start_date = nepali_datetime.date(sy, sm, sd)
                end_date = nepali_datetime.date(ey, em, ed)
                qs = qs.filter(from_date__gte=start_date, from_date__lte=end_date)
            except Exception:
                pass
                
        return qs

    def perform_create(self, serializer):
        try:
            employee = self.request.user.employee
        except Exception:
            raise serializers.ValidationError({'detail': 'You must have an employee profile to apply for leave.'})
        
        def to_nepali(date_val):
            if date_val is None:
                return None
            if isinstance(date_val, str):
                y, m, d = map(int, date_val.split('-'))
                return nepali_datetime.date(y, m, d)
            if isinstance(date_val, dt.date):
                return nepali_datetime.date(date_val.year, date_val.month, date_val.day)
            return date_val
        
        from_date = to_nepali(serializer.validated_data.get('from_date'))
        till_date = to_nepali(serializer.validated_data.get('till_date'))
        is_paid = serializer.validated_data.get('is_paid', True)
        is_half_day = serializer.validated_data.get('is_half_day', False)
        half_day_period = serializer.validated_data.get('half_day_period')

        if not from_date or not till_date:
            raise serializers.ValidationError({'detail': 'Both from date and till date are required.'})

        if is_half_day:
            till_date = from_date
        elif from_date > till_date:
            raise serializers.ValidationError({'detail': 'From date cannot be after Till date.'})

        org = employee.organization
        from calendar_app.utilities import get_holiday_dates
        holiday_keys = set()
        if org:
            curr_y, curr_m = from_date.year, from_date.month
            end_y, end_m = till_date.year, till_date.month
            while (curr_y, curr_m) <= (end_y, end_m):
                holiday_keys |= get_holiday_dates(org, curr_y, curr_m)
                if curr_m == 12:
                    curr_y += 1
                    curr_m = 1
                else:
                    curr_m += 1

        if is_half_day:
            is_sat = (from_date.weekday() == 6)
            is_hol = (from_date.year, from_date.month, from_date.day) in holiday_keys
            if is_sat or is_hol:
                raise serializers.ValidationError({
                    'detail': 'Cannot apply for half-day leave on a Saturday or public holiday.'
                })
            requested_days = 0.5
        else:
            # Count working days excluding Saturdays (weekday == 6) and organization public holidays
            days = 0.0
            curr = from_date
            while curr <= till_date:
                is_sat = (curr.weekday() == 6)
                is_hol = (curr.year, curr.month, curr.day) in holiday_keys
                if not is_sat and not is_hol:
                    days += 1.0
                try:
                    curr = curr + dt.timedelta(days=1)
                except Exception:
                    break
            requested_days = days

        if requested_days <= 0:
            raise serializers.ValidationError({'detail': 'The requested date range contains no working days (only Saturdays or public holidays).'})

        # Prevent duplicate or overlapping active (pending or approved) leave requests
        overlapping_qs = LeaveRequest.objects.filter(
            employee=employee,
            from_date__lte=till_date,
            till_date__gte=from_date,
        ).exclude(is_reviewed=True, is_approved=False)

        for existing in overlapping_qs:
            if not is_half_day or not existing.is_half_day:
                raise serializers.ValidationError({
                    'detail': f'You already have an active leave request overlapping with {existing.from_date} to {existing.till_date}.'
                })
            # Both are half-day leaves on the same date: block if same half_day_period (or unspecified)
            existing_period = (existing.half_day_period or '').strip().lower()
            new_period = (half_day_period or '').strip().lower()
            if not existing_period or not new_period or existing_period == new_period:
                raise serializers.ValidationError({
                    'detail': f'You already have an active half-day leave request ({existing.half_day_period or "Half Day"}) on {existing.from_date}.'
                })

        # Organization Leave Settings Check
        setting, _ = LeaveSetting.objects.get_or_create(
            organization=org,
            defaults={'paid_leave_during_provision': False, 'allow_intern_leave': True}
        )

        # Policy Rule 1: Intern Leave
        if getattr(employee, 'employee_type', None) == 'intern' and not setting.allow_intern_leave:
            raise serializers.ValidationError({
                'detail': 'Interns are not currently eligible to apply for leave per company policy.'
            })

        # Policy Rule 2: Provision Period Leave Eligibility
        if getattr(employee, 'is_in_provision', False) and not setting.paid_leave_during_provision and is_paid:
            raise serializers.ValidationError({
                'detail': 'Paid leave is not permitted during your provision/probation period. Please submit your request as Unpaid Leave.'
            })

        # Resolve LeaveType (Casual Leave or Sick Leave)
        leave_type = serializer.validated_data.get('type')
        if not leave_type:
            type_id = self.request.data.get('leave_type_id') or self.request.data.get('type')
            if type_id:
                try:
                    leave_type = LeaveType.objects.get(id=int(type_id))
                except Exception:
                    pass

        if not leave_type:
            cat_name = self.request.data.get('leave_category') or ('Casual Leave' if is_paid else 'Unpaid Leave')
            if org:
                leave_type = LeaveType.objects.filter(organization=org, name__iexact=cat_name).first()
            if not leave_type:
                leave_type = LeaveType.objects.filter(name__iexact=cat_name).first()

        # Fallback to Casual Leave for paid leave if unspecified
        if not leave_type and is_paid and org:
            ensure_default_leave_types_and_settings(org)
            leave_type = LeaveType.objects.filter(organization=org, is_casual_leave=True).first()

        # Policy Rule 3 & 4: Quota Validation
        # Unpaid leave is NOT restricted by quota.
        if is_paid and leave_type:
            today_np = nepali_datetime.date.today()
            if from_date.year > today_np.year:
                raise serializers.ValidationError({
                    'detail': f'Paid leave cannot be requested for a future fiscal year ({from_date.year}) before leave quota has accrued.'
                })
            # Cap accrual month at current Nepali month when applying in the current year so employees
            # cannot borrow unearned future months' leave accrual.
            effective_accrual_month = (
                min(from_date.month, today_np.month)
                if from_date.year == today_np.year
                else from_date.month
            )
            breakdown = get_employee_leave_breakdown(
                employee, year=from_date.year, month=effective_accrual_month
            )
            target = next((item for item in breakdown if item['leave_type']['id'] == leave_type.id), None)
            if not target:
                target = next((item for item in breakdown if leave_type.name.lower() in item['leave_type']['name'].lower()), None)

            if target:
                # Count other pending unreviewed paid requests of this type in this year
                pending_leaves = LeaveRequest.objects.filter(
                    employee=employee, is_approved=False, is_reviewed=False, type=leave_type, is_paid=True
                )
                pending_days = sum(lr.no_days for lr in pending_leaves if lr.from_date and getattr(lr.from_date, 'year', None) == from_date.year)
                available = max(0.0, round(target['available_this_month'] - pending_days, 2))

                if requested_days > available:
                    raise serializers.ValidationError({
                        'detail': f"Quota exceeded for {target['leave_type']['name']} this month. You requested {requested_days} day(s), but only have {available} day(s) available this month (Monthly Accrued: {target['accrued_to_date']}d, Taken: {target['paid_taken']}d, Pending: {pending_days}d)."
                    })

        doc_file = self.request.FILES.get('document') or serializer.validated_data.get('document')

        leave_req = serializer.save(
            employee=employee,
            organization=org,
            type=leave_type,
            from_date=from_date,
            till_date=till_date,
            is_paid=is_paid,
            remarks=serializer.validated_data.get('remarks', ''),
            document=doc_file,
            is_approved=False,
            is_reviewed=False,
            is_initial_approved=False,
        )
        send_leave_email(employee, leave_req)


class LeaveBalanceDetailAPIView(generics.RetrieveUpdateAPIView):
    model = LeaveBalance
    serializer_class = LeaveBalanceSerializer
    permission_classes = [IsAuthenticated]

    def get_queryset(self):
        try:
            employee = self.request.user.employee
        except:
            return Response({'error': 'Unauthorized'}, status=status.HTTP_403_FORBIDDEN)
            
        org = getattr(employee, 'organization', None)
        if not org and getattr(self.request.user, 'is_hr', False):
            from organization.models import Organization
            org = Organization.objects.first()
            
        return LeaveBalance.objects.filter(organization=org)
