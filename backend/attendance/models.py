from datetime import timedelta
from django.db import models, transaction
from nepali_datetime import datetime
from nepali_datetime_field.models import NepaliDateField
from math import radians, sin, cos, sqrt, atan2

from organization.models import Employee, Organization, OrganizationAddress
from notification.models import Notification

# Create your models here.

from utils.models import SoftDeleteModel

def format_timedelta(td):
    hours, remainder = divmod(td.seconds, 3600)
    minutes, seconds = divmod(remainder, 60)
    return f"{hours} hours {minutes} minutes"


class RemoteWorkPermission(models.Model):
    employee = models.OneToOneField(
        Employee, on_delete=models.CASCADE, null=True, related_name='remote_work_permission')
    is_allowed = models.BooleanField(default=False, null=True)
    remote_lat = models.FloatField(default=0)
    remote_lng = models.FloatField(default=0)
    from_date = NepaliDateField(null=True, blank=True)
    to_date = NepaliDateField(null=True, blank=True)

    def _has_valid_coords(self) -> bool:
        if self.remote_lat is None or self.remote_lng is None:
            return False
        return not (float(self.remote_lat) == 0.0 and float(self.remote_lng) == 0.0)

    def sync_expiry(self, today=None) -> bool:
        """
        Deterministically auto-revokes this permission in the database if its
        `to_date` has passed (`today > to_date`). Returns True if revoked now.
        """
        today = today or datetime.now().date()
        if self.is_allowed and self.to_date and today > self.to_date:
            self.is_allowed = False
            self.save(update_fields=['is_allowed'])
            return True
        return False

    def get_status(self, today=None) -> str:
        """
        Returns one of: 'active', 'scheduled', 'expired', or 'inactive'.
        Automatically revokes expired permissions on evaluation.
        """
        today = today or datetime.now().date()
        if self.to_date and today > self.to_date:
            if self.is_allowed:
                self.is_allowed = False
                self.save(update_fields=['is_allowed'])
            return 'expired'
        if not self.is_allowed or not self._has_valid_coords():
            return 'inactive'
        if self.from_date and today < self.from_date:
            return 'scheduled'
        return 'active'

    def has_perm(self, current_lat: float, current_lng: float, radius_meters: float = 50, today=None) -> bool:
        """
        Checks if the given coordinates are within a 50-meter radius (or custom radius_meters)
        of this employee's approved remote work location AND today falls within
        any configured [from_date, to_date] window.
        """
        if self.get_status(today=today) != 'active':
            return False

        EARTH_RADIUS = 6371000
        RADIUS_METERS = float(radius_meters) if radius_meters and radius_meters > 0 else 50.0

        delta_lat = radians(float(self.remote_lat) - float(current_lat))
        delta_lon = radians(float(self.remote_lng) - float(current_lng))

        a = (
            sin(delta_lat / 2) ** 2
            + cos(radians(float(current_lat))) *
            cos(radians(float(self.remote_lat))) *
            sin(delta_lon / 2) ** 2
        )
        c = 2 * atan2(sqrt(a), sqrt(1 - a))

        distance = EARTH_RADIUS * c
        return distance <= RADIUS_METERS


class CheckInOut(models.Model):
    attendance = models.ForeignKey(
        'Attendance', on_delete=models.CASCADE, related_name="check_ins_outs"
    )
    check_in = models.TimeField(null=True, blank=True)
    check_out = models.TimeField(null=True, blank=True)
    is_auto_checked_out = models.BooleanField(default=False)
    overtime_minutes = models.PositiveIntegerField(default=0)

    def __str__(self):
        return f"Check-in: {self.check_in}, Check-out: {self.check_out} for {self.attendance.date}"


class Attendance(SoftDeleteModel):
    organization = models.ForeignKey(Organization, on_delete=models.CASCADE)
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name="attendance"
    )
    date = NepaliDateField()
    is_remote = models.BooleanField(default=False, null=True, blank=True)
    check_in_lat = models.CharField(max_length=255, null=True, blank=True)
    check_in_lng = models.CharField(max_length=255, null=True, blank=True)
    check_in_photo = models.ImageField(upload_to='attendance/', null=True, blank=True)
    check_out_lat = models.CharField(max_length=255, null=True, blank=True)
    check_out_lng = models.CharField(max_length=255, null=True, blank=True)
    check_out_photo = models.ImageField(upload_to='attendance/', null=True, blank=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=['organization', 'employee', 'date'],
                condition=models.Q(is_deleted=False),
                name='unique_active_attendance_per_employee_day',
            ),
        ]

    def __str__(self):
        return f"Attendance on {self.date} for {self.employee}"

    @property
    def total_working_hours(self):
        import datetime as _py_dt

        base_day = _py_dt.date(2000, 1, 1)
        total_seconds = 0
        for check_in_out in self.check_ins_outs.all():
            if check_in_out.check_in and check_in_out.check_out:
                cin = _py_dt.datetime.combine(base_day, check_in_out.check_in)
                cout = _py_dt.datetime.combine(base_day, check_in_out.check_out)
                if cout < cin:
                    cout += _py_dt.timedelta(days=1)
                total_seconds += (cout - cin).total_seconds()
        return (format_timedelta(timedelta(seconds=total_seconds)), total_seconds)

    def check_in_timestamp(self):
        first_check_in = self.check_ins_outs.all().order_by("id").first()
        return first_check_in.check_in

    def check_out_timestamp(self):
        last_check_out = self.check_ins_outs.all().order_by("id").last()
        if last_check_out:
            return last_check_out.check_out
        else:
            return None

    def has_checked_in(self) -> bool:
        """
        Returns True if employee has checked in
        """
        first_check_in = self.check_ins_outs.all().order_by("id").first()
        return bool(first_check_in and first_check_in.check_in)

    def working_hour(self):
        today = datetime.now().date()
        current_time = datetime.now().time()

        total_seconds = 0

        # Get all check-ins and check-outs for today
        check_ins = self.check_ins_outs.filter(
            check_in__isnull=False).order_by('check_in')

        check_outs = self.check_ins_outs.filter(
            check_out__isnull=False).order_by('check_out')

        # Calculate durations for each check-in and check-out pair
        for check_in, check_out in zip(check_ins, check_outs):
            cin = datetime.combine(today, check_in.check_in)
            cout = datetime.combine(today, check_out.check_out)
            if cout < cin:
                cout += timedelta(days=1)
            total_seconds += (cout - cin).total_seconds()

        # If there are check-ins without corresponding check-outs, add time till now
        if check_ins and (not check_outs or len(check_ins) > len(check_outs)):
            last_check_in = check_ins.last()
            if last_check_in.check_in and not last_check_in.check_out:
                total_seconds += (
                    (datetime.combine(today, current_time) -
                     datetime.combine(today, last_check_in.check_in)).total_seconds()
                )
        return timedelta(seconds=total_seconds)

    def formated_working_hour(self):
        # Assuming this method returns a timedelta
        working_hour = self.working_hour()
        if working_hour:
            total_seconds = int(working_hour.total_seconds())
            hours, remainder = divmod(total_seconds, 3600)
            minutes, seconds = divmod(remainder, 60)
            return f"{hours} Hrs {minutes} Mins"
        return "N/A"

    def get_recent_checkin(self):
        recent_check_in = (
            self.check_ins_outs.filter(
                check_in__isnull=False  # Ensure check_in is not null
            )
            .order_by("-check_in")
            .first()
        )
        return recent_check_in if recent_check_in else None

    @staticmethod
    def check_in(employee: Employee, lat: float, lng: float, within_radius: bool, photo=None, now_np=None):
        """
        Handles the check-in process for an employee.

        Args:
            employee (Employee): The employee who is checking in.
            lat (float): The latitude of the check-in location.
            lng (float): The longitude of the check-in location.
            within_radius (bool): Indicates if the check-in is within the organization's allowed radius.

        Raises:
            ValueError: If the employee tries to check in again without checking out first.

        Returns:
            CheckInOut: The created CheckInOut instance representing the check-in.
        """
        organization: Organization = employee.organization
        admin_users = organization.admin_users.all()
        now_dt = now_np or datetime.now()
        today = now_dt.date()

        with transaction.atomic():
            # Serialize concurrent check-in/out requests for this employee across workers
            Employee.objects.select_for_update().filter(pk=employee.pk).first()

            attendance = (
                Attendance.objects.select_for_update()
                .filter(organization=organization, employee=employee, date=today)
                .order_by('id')
                .first()
            )
            if attendance is None:
                attendance = Attendance.objects.create(
                    organization=organization,
                    employee=employee,
                    date=today,
                    check_in_lat=lat,
                    check_in_lng=lng,
                    is_remote=not within_radius,
                    check_in_photo=photo,
                )
            else:
                has_prior_sessions = attendance.check_ins_outs.filter(
                    check_in__isnull=False
                ).exists()
                if not has_prior_sessions:
                    attendance.check_in_lat = lat
                    attendance.check_in_lng = lng
                    attendance.is_remote = not within_radius
                else:
                    # If any session today was on-site (within_radius=True), keep the day classified as on-site
                    if within_radius:
                        attendance.is_remote = False
                if photo:
                    attendance.check_in_photo = photo
                attendance.save()

            # Ensure there are no open check-ins without a check-out
            if attendance.check_ins_outs.filter(check_out__isnull=True).exists():
                raise ValueError(
                    "You cannot check in again without checking out first."
                )

            # Create a new check-in record
            check_in_out = CheckInOut.objects.create(
                attendance=attendance,
                check_in=now_dt.time()
            )

        # Create and assign notifications
        Notification.objects.create(
            user=employee.user,
            title=f'{employee} checked in',
            message=f'{employee} checked in at {check_in_out.check_in}'
        )

        for user in admin_users:
            Notification.objects.create(
                user=user,
                title=f'{employee} checked in',
                message=f"{employee} checked in at {check_in_out.check_in}",
                is_read=False
            )

        return check_in_out

    @staticmethod
    def check_out(employee, lat, lng, within_radius, photo=None, now_np=None):
        """
        Handles the check-out process for an employee.

        Args:
            employee (Employee): The employee who is checking out.
            lat (float): The latitude of the check-out location.
            lng (float): The longitude of the check-out location.
            within_radius (bool): Indicates if the check-out is within the organization's allowed radius.

        Raises:
            ValueError: If no attendance record exists for today or if there is no open check-in.

        Returns:
            CheckInOut: The updated CheckInOut instance representing the check-out.
        """
        organization: Organization = employee.organization
        admin_users = organization.admin_users.all()
        now_dt = now_np or datetime.now()
        today = now_dt.date()

        with transaction.atomic():
            # Serialize concurrent check-in/out requests for this employee across workers
            Employee.objects.select_for_update().filter(pk=employee.pk).first()

            # Retrieve today's attendance for the employee
            attendance = (
                Attendance.objects.select_for_update()
                .filter(
                    organization=employee.organization,
                    employee=employee,
                    date=today,
                )
                .order_by('id')
                .first()
            )
            if not attendance:
                raise ValueError("No attendance record found for today.")

            # Update check-out location details (preserve check-in's is_remote classification
            # unless it wasn't set on check-in)
            attendance.check_out_lat = lat
            attendance.check_out_lng = lng
            if attendance.is_remote is None:
                attendance.is_remote = not within_radius
            if photo:
                attendance.check_out_photo = photo
            attendance.save()

            # Find the open check-in record
            check_in_out = (
                attendance.check_ins_outs.filter(check_out__isnull=True)
                .order_by('id')
                .first()
            )
            if not check_in_out:
                raise ValueError("You must check in before checking out.")

            # Record the actual check-out time
            current_time = now_dt.time()
            check_in_out.check_out = current_time
            check_in_out.save()

        # Create and assign notifications
        Notification.objects.create(
            user=employee.user,
            title=f'{employee} checked out',
            message=f'{employee} checked out at {check_in_out.check_out}',
            is_read=False,
        )

        for user in admin_users:
            Notification.objects.create(
                user=user,
                title=f'{employee} checked out',
                message=f'{employee} checked out at {check_in_out.check_out}',
                is_read=False,
            )

        return check_in_out

    @staticmethod
    def has_checked_in_today(employee):
        # Get today's date
        today = datetime.now().date()

        # Check if an attendance record exists for today
        attendance = Attendance.objects.filter(
            employee=employee, date=today).first()

        if not attendance:
            return False
        # Check if there is a check-in today without a check-out
        has_open_check_in = attendance.check_ins_outs.filter(
            check_in__isnull=False, check_out__isnull=True).exists()
        return has_open_check_in

    @staticmethod
    def attendance_exists_today(employee):
        # Get today's date
        today = datetime.now().date()

        # Check if today's attendance exists for the given employee
        attendance_exists = Attendance.objects.filter(
            employee=employee, date=today).exists()

        return attendance_exists

    @staticmethod
    def check_in_time(employee):
        # Get today's date
        today = datetime.now().date()

        # Find today's attendance for the employee
        attendance = Attendance.objects.filter(
            employee=employee, date=today).first()

        if not attendance:
            return None

        # Query all check-ins for today
        recent_check_in = attendance.check_ins_outs.filter(
            check_in__isnull=False).order_by('-check_in').first()

        if recent_check_in:
            return recent_check_in
        return None  # No check-ins recorded today

    @staticmethod
    def most_recent_check_out(employee):
        # Get today's date
        today = datetime.now().date()

        # Find today's attendance for the employee
        attendance = Attendance.objects.filter(
            employee=employee, date=today).first()
        if not attendance:
            return None  # No attendance record for today

        # Query all check-outs for today
        recent_check_out = attendance.check_ins_outs.filter(
            check_out__isnull=False).order_by('-check_out').first()

        if recent_check_out:
            return recent_check_out.check_out

        return None  # No check-outs recorded today

    @staticmethod
    def total_working_hours_today(employee):
        today = datetime.now().date()
        current_time = datetime.now().time()

        # Find today's attendance for the employee
        attendance = Attendance.objects.filter(
            employee=employee, date=today).first()
        if not attendance:
            return None  # No attendance record for today

        total_seconds = 0

        # Get all check-ins and check-outs for today
        check_ins = attendance.check_ins_outs.filter(
            check_in__isnull=False).order_by('check_in')
        check_outs = attendance.check_ins_outs.filter(
            check_out__isnull=False).order_by('check_out')

        # Calculate durations for each check-in and check-out pair
        for check_in, check_out in zip(check_ins, check_outs):
            total_seconds += (
                (datetime.combine(today, check_out.check_out) -
                 datetime.combine(today, check_in.check_in)).total_seconds()
            )

        # If there are check-ins without corresponding check-outs, add time till now
        if check_ins and (not check_outs or len(check_ins) > len(check_outs)):
            last_check_in = check_ins.last()
            if last_check_in.check_in and not last_check_in.check_out:
                total_seconds += (
                    (datetime.combine(today, current_time) -
                     datetime.combine(today, last_check_in.check_in)).total_seconds()
                )

        return timedelta(seconds=total_seconds)

    @staticmethod
    def percentage_of_shift_covered(employee: Employee):
        organization: Organization = employee.organization

        shift_start = datetime.combine(
            datetime.now().date(), organization.opening_time)
        shift_end = datetime.combine(
            datetime.now().date(), organization.closing_time)
        total_shift_duration = (shift_end - shift_start).total_seconds()

        if total_shift_duration <= 0:
            return 0

        # Calculate total worked hours today
        worked_hours = Attendance.total_working_hours_today(employee)
        if worked_hours:
            worked_seconds = worked_hours.total_seconds()
            # Calculate percentage of shift covered
            percentage = (worked_seconds / total_shift_duration) * 100
            formatted_hours = f"{int(worked_hours.total_seconds() // 3600):02} Hrs : {int((worked_hours.total_seconds() % 3600) // 60):02} Mins"
        else:
            formatted_hours = "00 Hrs : 00 Mins"
            percentage = 0

        return formatted_hours, int(percentage)

    @staticmethod
    def get_attendance_of_selected_month(employee: Employee, year: int | None = None, month: int | None = None):
        """
            Retrieves all attendance records for a given employee for the specified month and year.

            This static method filters the attendance records for the specified employee by 
            iterating through all attendance entries and selecting those that match the given 
            year and month. It then filters the `Attendance` model by the selected attendance IDs.

            Parameters:
            employee (Employee): The employee whose attendance is being retrieved.
            month (int, optional): The month (1-12) for which the attendance is requested. 
                                Defaults to None. If None, no filtering by month is done.
            year (int, optional): The year for which the attendance is requested. Defaults to None. 
                                If None, no filtering by year is done.

            Returns:
            QuerySet[Attendance]: A QuerySet of filtered attendance records for the specified 
                                month and year, ordered by date in ascending order.
        """
        attendance_list = Attendance.objects.filter(
            organization=employee.organization, employee=employee
        )
        filter_attendance_id_list = []

        for attendance in attendance_list:
            if (
                attendance.date.year == year
                and attendance.date.month == month
            ):
                # if attendance.has_checked_in_today:
                filter_attendance_id_list.append(attendance.id)

        return Attendance.objects.filter(id__in=filter_attendance_id_list).order_by('date')

    @staticmethod
    def get_no_of_present_days(employee: Employee, year: int | None = None, month: int | None = None) -> int:
        if year is None:
            year = datetime.today().year
        if month is None:
            month = datetime.today().month
        total_attendance = Attendance.get_attendance_of_selected_month(
            employee=employee, year=year, month=month)
        attendance_list = [
            attendance for attendance in total_attendance if attendance.has_checked_in()]
        return len(attendance_list)


class RemoteWorkRequest(SoftDeleteModel):
    STATUS_CHOICES = (
        ('pending', 'Pending'),
        ('approved', 'Approved'),
        ('rejected', 'Rejected'),
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name='remote_work_requests'
    )
    latitude = models.FloatField()
    longitude = models.FloatField()
    from_date = NepaliDateField(null=True, blank=True)
    to_date = NepaliDateField(null=True, blank=True)
    reason = models.TextField()
    status = models.CharField(max_length=20, choices=STATUS_CHOICES, default='pending')
    created_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return f"Remote Request by {self.employee} ({self.status})"


class AttendanceCorrectionRequest(SoftDeleteModel):
    """
    Allows an employee to request a correction for a missed or incorrect attendance record.
    An admin can approve (auto-creates Attendance + CheckInOut) or reject the request.
    """
    STATUS_CHOICES = (
        ('pending', 'Pending'),
        ('approved', 'Approved'),
        ('rejected', 'Rejected'),
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name='correction_requests'
    )
    requested_date = NepaliDateField()
    requested_check_in = models.TimeField(null=True, blank=True)
    requested_check_out = models.TimeField(null=True, blank=True)
    reason = models.TextField()
    status = models.CharField(max_length=20, choices=STATUS_CHOICES, default='pending')
    admin_note = models.TextField(null=True, blank=True)
    reviewed_by = models.ForeignKey(
        'authentication.Account',
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name='reviewed_corrections',
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ['-created_at']

    def __str__(self):
        return f"Correction by {self.employee} for {self.requested_date} ({self.status})"


class OvertimeRequest(SoftDeleteModel):
    """
    Allows an employee to request Overtime (pre-approval for today/future OR
    post-shift claim up to 7 days back). When OrganizationSettings.require_overtime_approval
    is enabled, official overtime only displays in Attendance Logs, Analytics Chart,
    and CSV exports once an Admin approves this request.
    """
    STATUS_CHOICES = (
        ('pending', 'Pending'),
        ('approved', 'Approved'),
        ('rejected', 'Rejected'),
    )
    organization = models.ForeignKey(
        Organization, on_delete=models.CASCADE, related_name='overtime_requests'
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name='overtime_requests'
    )
    requested_date = NepaliDateField()
    requested_minutes = models.PositiveIntegerField()
    approved_minutes = models.PositiveIntegerField(null=True, blank=True)
    actual_eligible_minutes = models.PositiveIntegerField(default=0)
    reason = models.TextField()
    status = models.CharField(max_length=20, choices=STATUS_CHOICES, default='pending')
    admin_note = models.TextField(null=True, blank=True)
    reviewed_by = models.ForeignKey(
        'authentication.Account',
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name='reviewed_overtime_requests',
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ['-created_at']
        indexes = [
            models.Index(fields=['organization', 'status', 'requested_date']),
            models.Index(fields=['employee', 'requested_date']),
        ]

    def __str__(self):
        return f"OT Request by {self.employee} for {self.requested_date} ({self.requested_minutes}m, {self.status})"


class LateArrivalRequest(SoftDeleteModel):
    """
    Allows an employee to request advance notice (today/upcoming) or recent excuse
    (up to 3 days back) for arriving late. When Admin approves:
      - Shows a 'Late Approved' badge on Daily Attendance Logs & CSV exports
      - Excuses the late check-in in Admin Punctuality views
      - Extends that day's Strict Overtime check-in grace up to expected_arrival_time
        (employee still must work full shift hours & stay past checkout grace for OT).
    """
    STATUS_CHOICES = (
        ('pending', 'Pending'),
        ('approved', 'Approved'),
        ('rejected', 'Rejected'),
    )
    organization = models.ForeignKey(
        Organization, on_delete=models.CASCADE, related_name='late_arrival_requests'
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name='late_arrival_requests'
    )
    requested_date = NepaliDateField()
    expected_arrival_time = models.TimeField()
    reason = models.TextField()
    status = models.CharField(max_length=20, choices=STATUS_CHOICES, default='pending')
    admin_note = models.TextField(null=True, blank=True)
    reviewed_by = models.ForeignKey(
        'authentication.Account',
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name='reviewed_late_arrivals',
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ['-created_at']
        indexes = [
            models.Index(fields=['organization', 'status', 'requested_date']),
            models.Index(fields=['employee', 'requested_date']),
        ]

    def __str__(self):
        return f"Late Arrival by {self.employee} on {self.requested_date} ({self.expected_arrival_time}, {self.status})"


class WorkActivityLog(models.Model):
    """
    Independent daily Break & Work Activity log (Lunch, Tea/Coffee, Personal, Other,
    Meeting, Field Visit). Completely decoupled from core Attendance / CheckInOut and
    payroll calculations — used for Admin live status visibility, Net Active Hours,
    and informational High Break fluctuation indicators.
    """
    CATEGORY_CHOICES = (
        ('lunch', 'Lunch'),
        ('tea', 'Tea / Coffee'),
        ('personal', 'Personal'),
        ('other', 'Other'),
        ('meeting', 'Meeting'),
        ('field_visit', 'Field Visit'),
    )
    BREAK_CATEGORIES = frozenset({'lunch', 'tea', 'personal', 'other'})

    organization = models.ForeignKey(
        Organization, on_delete=models.CASCADE, related_name='activity_logs'
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name='activity_logs'
    )
    date = NepaliDateField()
    category = models.CharField(max_length=32, choices=CATEGORY_CHOICES, default='lunch')
    is_break = models.BooleanField(default=True)
    note = models.CharField(max_length=255, blank=True, default='')
    start_time = models.TimeField()
    end_time = models.TimeField(null=True, blank=True)
    duration_minutes = models.PositiveIntegerField(default=0)
    auto_closed = models.BooleanField(default=False)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ['start_time', 'id']
        indexes = [
            models.Index(fields=['organization', 'date']),
            models.Index(fields=['employee', 'date']),
        ]

    def save(self, *args, **kwargs):
        self.is_break = self.category in self.BREAK_CATEGORIES
        super().save(*args, **kwargs)

    @property
    def category_label(self) -> str:
        return dict(self.CATEGORY_CHOICES).get(self.category, self.category.replace('_', ' ').title())

    def compute_duration_seconds(self, now_time=None) -> int:
        import datetime as _py_dt

        ref_end = self.end_time or now_time
        if not self.start_time or not ref_end:
            return 0
        base = _py_dt.date(2000, 1, 1)
        start_dt = _py_dt.datetime.combine(base, self.start_time)
        end_dt = _py_dt.datetime.combine(base, ref_end)
        diff = int((end_dt - start_dt).total_seconds())
        return max(0, diff)

    def close_at(self, end_time, auto_closed: bool = False):
        self.end_time = end_time
        secs = self.compute_duration_seconds(now_time=end_time)
        self.duration_minutes = int(secs // 60)
        self.auto_closed = auto_closed
        self.save(update_fields=['end_time', 'duration_minutes', 'auto_closed'])

    def __str__(self):
        state = f"{self.duration_minutes}m" if self.end_time else "active"
        return f"{self.employee} - {self.category_label} on {self.date} ({state})"


