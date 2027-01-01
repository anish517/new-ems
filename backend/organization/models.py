import datetime as _py_dt
from django.db import models
from django.contrib.auth import get_user_model
from django.utils.text import slugify
from nepali_datetime_field.models import NepaliDateField
from utils.models import SoftDeleteModel

User = get_user_model()

# Create your models here.


class OrganizationType(models.Model):
    name = models.CharField(max_length=255)
    slug = models.SlugField(null=True, blank=True)

    def __str__(self) -> str:
        return f"{self.name}"

    def save(self, *args, **kwargs):
        if not self.id:
            super(OrganizationType, self).save(*args, **kwargs)
            self.slug = slugify(f"{self.name}-{self.id}")
            kwargs["force_insert"] = False
            super(OrganizationType, self).save(*args, **kwargs)
        else:
            if not self.slug:
                self.slug = slugify(f"{self.name}-{self.id}")
            super(OrganizationType, self).save(*args, **kwargs)


class Organization(models.Model):
    name = models.CharField(max_length=255, verbose_name="Organization name")
    website = models.URLField(
        max_length=255, verbose_name="Organization website", null=True, blank=True
    )
    type_of_organization = models.ForeignKey(
        OrganizationType, on_delete=models.SET_NULL, null=True, blank=True
    )
    contact_person = models.CharField(max_length=255, null=True, blank=True)
    contact_number = models.CharField(max_length=255, null=True, blank=True)
    admin_users = models.ManyToManyField(User, related_name="organization")
    opening_time = models.TimeField(null=True, blank=True)
    closing_time = models.TimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True, null=True)

    def __str__(self):
        return f"{self.name}"

    @property
    def primary_address(self):
        return self.address.filter(primary=True)[0]

    @property
    def addresses(self):
        return self.address.all()

    @property
    def departments(self):
        return self.department.all()

    @property
    def employees(self):
        return Employee.objects.filter(post__department__organization=self).distinct()

    @property
    def posts(self):
        return Post.objects.filter(department__organization=self).distinct()


class OrganizationAddress(models.Model):
    STATE_CHOICES = [
        ("province_1", "Province No. 1"),
        ("province_2", "Province No. 2 (Madhesh Province)"),
        ("bagmati", "Bagmati Province"),
        ("gandaki", "Gandaki Province"),
        ("lumbini", "Lumbini Province"),
        ("karnali", "Karnali Province"),
        ("sudurpaschim", "Sudurpashchim Province"),
    ]
    address_line_1 = models.CharField(max_length=255)
    address_line_2 = models.CharField(max_length=255)
    city = models.CharField(max_length=255, null=True, blank=True)
    state = models.CharField(max_length=255, choices=STATE_CHOICES)
    organization = models.ForeignKey(
        Organization, on_delete=models.CASCADE, related_name="address"
    )
    primary = models.BooleanField(default=False)
    latitude = models.FloatField(default=0)
    longitude = models.FloatField(default=0)

    def __str__(self) -> str:
        return f"{self.organization.name}, {self.city}, {self.state}"


class Department(models.Model):
    organization = models.ForeignKey(
        Organization,
        on_delete=models.CASCADE,
        related_name="department",
        null=True,
        blank=True,
    )
    department_name = models.CharField(max_length=255)
    department_slug = models.SlugField(unique=True, null=True, blank=True)
    parent_department = models.ForeignKey(
        "self", on_delete=models.SET_NULL, null=True, blank=True
    )

    def __str__(self):
        return self.department_name

    class Meta:
        unique_together = ("department_name", "organization")

    def save(self, *args, **kwargs):
        if not self.id:
            super(Department, self).save(*args, **kwargs)
            self.department_slug = slugify(f"{self.department_name}-{self.id}")
            kwargs["force_insert"] = False
            super(Department, self).save(*args, **kwargs)
        else:
            if not self.department_slug:
                self.department_slug = slugify(
                    f"{self.department_name}-{self.id}")
            super(Department, self).save(*args, **kwargs)

    @property
    def employees(self):
        return Employee.objects.filter(post__in=self.posts.all())

    @property
    def posts(self):
        return self.posts.all()


class Post(models.Model):
    department = models.ForeignKey(
        Department, on_delete=models.CASCADE, related_name="posts"
    )
    title = models.CharField(max_length=100)

    def __str__(self) -> str:
        return f"{self.title}"

    @property
    def employees(self):
        return Employee.objects.filter(post=self)

    @property
    def organization(self) -> Organization:
        return self.department.organization


class Employee(SoftDeleteModel):
    GENDER_CHOICES = (
        ("male", "Male"),
        ("female", "Female"),
        ("others", "Others"),
    )

    EMPLOYEE_TYPES = (
        ("full_time", "Full time"),
        ("part_time", "Part time"),
        ("intern", "Intern"),
        ("contract", "Contract"),
    )

    id_prefix = models.CharField(
        max_length=255, null=True, blank=True, verbose_name="Employee ID"
    )
    user = models.OneToOneField(User, on_delete=models.CASCADE)
    post = models.ForeignKey(
        "Post",
        on_delete=models.SET_NULL,
        related_name="employees",
        verbose_name="Designation",
        null=True,
        blank=False,
    )

    gender = models.CharField(
        max_length=10, choices=GENDER_CHOICES, blank=False, null=False
    )

    date_of_birth = NepaliDateField(null=True, blank=False)
    date_of_joining = NepaliDateField(null=True, blank=True, verbose_name="Date of Joining")

    father_name = models.CharField(
        max_length=255, null=False, blank=False, verbose_name="Father's name"
    )
    grandfather_name = models.CharField(
        max_length=255, null=True, blank=True, verbose_name="Grandfather's name"
    )
    blood_group = models.CharField(max_length=5, null=True, blank=True)
    emergency_phone_number = models.CharField(max_length=255, null=True, blank=True)
    phone_no = models.CharField(max_length=255, null=False, blank=False)
    official_email = models.EmailField(max_length=255, null=False, blank=False)
    personal_email = models.EmailField(max_length=255, null=False, blank=False)
    is_active = models.BooleanField(default=True, blank=False)
    MARITAL_STATUS_CHOICES = (
        ("single", "Single"),
        ("married", "Married"),
    )

    employee_type = models.CharField(
        max_length=255, null=True, choices=EMPLOYEE_TYPES, default="full_time"
    )
    marital_status = models.CharField(
        max_length=10, choices=MARITAL_STATUS_CHOICES, default="single", null=True, blank=True
    )
    pan_number = models.CharField(
        max_length=50, null=True, blank=True, verbose_name="PAN Number"
    )
    is_in_provision = models.BooleanField(
        default=False, verbose_name="In Provision/Probation Period"
    )

    class Meta:
        ordering = ["user__first_name", "user__last_name"]
        verbose_name = "Employee"
        verbose_name_plural = "Employees"

    def __str__(self):
        return f"{self.user.full_name}"

    def delete(self, *args, **kwargs):
        super().delete(*args, **kwargs)
        if self.user:
            self.user.is_active = False
            self.user.save()

    @property
    def get_id(self):
        if self.id_prefix and str(self.id_prefix).strip():
            return str(self.id_prefix).strip()
        return ""

    @property
    def organization(self):
        return (
            self.post.department.organization
            if self.post and self.post.department
            else None
        )

    @property
    def department(self):
        return self.post.department if self.post else None

    def is_company_admin(self):
        return (
            self.user in self.organization.admin_users.all()
            if self.organization
            else False
        )


class Address(models.Model):
    ADDRESS_TYPE = (
        ("permanent", "Permanent"),
        ("temporary", "Temporary"),
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, null=True, related_name="address"
    )
    state = models.CharField(max_length=255, null=True)
    district = models.CharField(max_length=255, null=True)
    street = models.CharField(max_length=255, null=True)
    type = models.CharField(max_length=255, null=True)

    def __str__(self):
        return self.employee.user.full_name


class NationalIdDetail(models.Model):
    employee = models.OneToOneField(
        Employee, on_delete=models.CASCADE, null=True, related_name='national_id')
    national_id_no = models.CharField(max_length=255, null=True, blank=True)
    citizenship_no = models.CharField(max_length=255, null=True, blank=True)
    martial_status = models.CharField(max_length=255, null=True)

    def __str__(self):
        return self.employee.user.full_name


class Qualification(models.Model):
    employee = models.ForeignKey(
        Employee,
        on_delete=models.CASCADE,
        related_name="qualification",
        null=True,
        blank=False,
    )
    college = models.CharField(max_length=255, null=True, blank=False)
    degree = models.CharField(max_length=255, null=True, blank=False)
    field_of_study = models.CharField(max_length=255, null=True, blank=False)
    start_date = models.DateField(null=True, blank=False)
    end_date = models.DateField(null=True, blank=False)

    def __str__(self):
        return self.employee.user.full_name


class BankDetail(models.Model):
    employee = models.ForeignKey(Employee, on_delete=models.CASCADE, null=True)
    bank_name = models.CharField(max_length=255, null=True, blank=True)
    account_name = models.CharField(max_length=255, null=True, blank=True)
    account_number = models.CharField(max_length=255, blank=True)

    def __str__(self):
        return self.employee.user.full_name


class Document(models.Model):
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, null=True, related_name="documents"
    )
    name = models.CharField(max_length=255, null=True, blank=True)
    file = models.FileField(upload_to="employee/", null=True, blank=True)

    def __str__(self):
        return self.employee.user.full_name


class EmployeeDocument(models.Model):
    employee = models.OneToOneField(
        Employee,
        on_delete=models.CASCADE,
        related_name="employee_document",
        null=True,
        blank=True,
    )
    citizenship = models.FileField(
        upload_to="employee/", blank=True, null=True)
    pan_card = models.FileField(upload_to="employee/", blank=True, null=True)
    cv = models.FileField(upload_to="employee/", blank=True, null=True)
    cover_letter = models.FileField(
        upload_to="employee/", blank=True, null=True)
    contract = models.FileField(upload_to="employee/", blank=True, null=True)

    def __str__(self):
        return f"{self.employee}"

    @property
    def academic_documents(self):
        return self.academic_documents.all()

    def delete(self, *args, **kwargs):
        self.citizenship.delete(save=False)
        self.pan_card.delete(save=False)
        self.cv.delete(save=False)
        self.cover_letter.delete(save=False)
        self.contract.delete(save=False)
        super().delete(*args, **kwargs)

    def save(self, *args, **kwargs):
        if self.pk:
            old_instance = EmployeeDocument.objects.get(pk=self.pk)
            if self.citizenship and old_instance.citizenship != self.citizenship:
                old_instance.citizenship.delete(save=False)
            if self.pan_card and old_instance.pan_card != self.pan_card:
                old_instance.pan_card.delete(save=False)
            if self.cv and old_instance.cv != self.cv:
                old_instance.cv.delete(save=False)
            if self.cover_letter and old_instance.cover_letter != self.cover_letter:
                old_instance.cover_letter.delete(save=False)
            if self.contract and old_instance.contract != self.contract:
                old_instance.contract.delete(save=False)
        super().save(*args, **kwargs)


class OtherDocument(models.Model):
    employee_document = models.ForeignKey(
        EmployeeDocument, on_delete=models.CASCADE, related_name="other_files"
    )
    name = models.CharField(max_length=255, null=True, blank=True)
    file = models.FileField(upload_to="employee/", blank=True, null=True)

    def __str__(self):
        return f"{self.name}"

    def delete(self, *args, **kwargs):
        self.file.delete(save=False)
        super().delete(*args, **kwargs)

    def save(self, *args, **kwargs):
        if self.pk:
            old_instance = OtherDocument.objects.get(pk=self.pk)
            old_instance.file.delete()
        super().save(*args, **kwargs)


class EmployeeAnalysisReport(models.Model):
    organization = models.ForeignKey(Organization, on_delete=models.CASCADE)
    employee = models.ForeignKey(Employee, on_delete=models.CASCADE)
    date = NepaliDateField(null=True, blank=True)
    task_score = models.FloatField(default=0)
    attendance_score = models.FloatField(default=0)

    def __str__(self):
        return f"{self.employee.user.full_name}"

    @property
    def analysis_score(self):
        total_score = (self.task_score + self.attendance_score) / 2
        return round(total_score, 2)

    @property
    def feedbacks(self):
        return EmployeeAnalysisReportFeedback.objects.filter(report=self)


class EmployeeAnalysisReportFeedback(models.Model):
    report = models.ForeignKey(
        EmployeeAnalysisReport, on_delete=models.CASCADE, null=True, blank=True
    )
    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, null=True, blank=True
    )
    content = models.CharField(max_length=500)


class OrganizationFolder(models.Model):
    organization = models.ForeignKey(
        Organization, on_delete=models.CASCADE, related_name="folders", null=True
    )
    title = models.CharField(max_length=255)
    parent = models.ForeignKey("self", on_delete=models.CASCADE, null=True)

    def __str__(self) -> str:
        return self.title


def file_upload_path(instance, filename):
    """
    Custom upload path function based on the organization and folder.
    """
    if instance.folder:
        return f"files/{instance.organization.name}/{instance.folder.title}/{filename}"
    else:
        return f"files/{instance.organization.name}/{filename}"


class OrganizationFile(models.Model):
    organization = models.ForeignKey(
        Organization, on_delete=models.CASCADE, null=True, related_name="files"
    )
    folder = models.ForeignKey(
        OrganizationFolder, on_delete=models.CASCADE, null=True, related_name="files"
    )
    title = models.CharField(max_length=255)
    description = models.TextField(max_length=500, null=True, blank=True)
    file = models.FileField(upload_to=file_upload_path)

    def __str__(self):
        return self.title


class OrganizationSettings(models.Model):
    """Centralized settings for each organization — geolocation, attendance rules."""
    CHECKOUT_MODE_CHOICES = (
        ("manual", "Manual Check-Out"),
        ("auto", "Auto Check-Out"),
    )

    organization = models.OneToOneField(
        Organization, on_delete=models.CASCADE, related_name="settings"
    )
    # Office geolocation
    office_latitude = models.FloatField(null=True, blank=True)
    office_longitude = models.FloatField(null=True, blank=True)
    allowed_attendance_radius = models.IntegerField(default=100, help_text="Radius in meters")

    # Attendance toggles
    enable_in_office_attendance = models.BooleanField(default=True)
    enable_remote_attendance = models.BooleanField(default=True)

    # Shift schedule, check-out mode & overtime policy
    checkout_mode = models.CharField(
        max_length=16,
        choices=CHECKOUT_MODE_CHOICES,
        default="auto",
        help_text="Manual Check-Out (supports Overtime) or Auto Mode (Auto In & Out)",
    )
    enforce_check_in_window = models.BooleanField(
        default=False,
        help_text="When enabled, employees can only check in between Check-In Time and Check-Out Time",
    )
    check_in_time = models.TimeField(
        default=_py_dt.time(9, 30),
        null=True,
        blank=True,
        help_text="Scheduled shift check-in time (start of allowed check-in window)",
    )
    check_out_time = models.TimeField(
        default=_py_dt.time(17, 0),
        null=True,
        blank=True,
        help_text="Scheduled shift check-out time (end of check-in window & auto-checkout / overtime baseline)",
    )
    overtime_grace_minutes = models.PositiveIntegerField(
        default=10,
        help_text="Minutes past Check-Out Time / shift duration before checkout is flagged as Overtime",
    )
    OVERTIME_POLICY_MODE_CHOICES = [
        ("strict_checkin_and_shift", "Strict Check-In + Full Shift"),
        ("full_shift_duration", "Full Shift Duration"),
        ("after_checkout_only", "After Check-Out Time Only"),
    ]
    overtime_enabled = models.BooleanField(
        default=True,
        help_text="Master toggle to enable or disable overtime tracking organization-wide",
    )
    overtime_policy_mode = models.CharField(
        max_length=32,
        choices=OVERTIME_POLICY_MODE_CHOICES,
        default="strict_checkin_and_shift",
        help_text="Overtime eligibility policy (strict check-in + full shift, full shift duration, or legacy checkout time only)",
    )
    overtime_checkin_grace_minutes = models.PositiveIntegerField(
        default=10,
        help_text="Minutes past scheduled Check-In Time still eligible for Overtime under Strict Check-In mode",
    )
    deduct_breaks_from_overtime = models.BooleanField(
        default=False,
        help_text="When enabled, logged break time is deducted from worked hours before evaluating Overtime",
    )
    require_overtime_approval = models.BooleanField(
        default=True,
        help_text="When enabled, overtime only displays on UI and CSV after an Admin approves an Overtime Request",
    )
    auto_checkout_enabled_since = NepaliDateField(
        null=True,
        blank=True,
        help_text="Nepali date when Auto Check-Out was enabled (prevents retroactively closing older sessions)",
    )
    max_daily_break_minutes = models.PositiveIntegerField(
        default=60,
        help_text="Soft daily break threshold in minutes before flagging High Break fluctuation (informational only)",
    )

    # Performance feature toggle
    enable_daily_performance = models.BooleanField(default=True, verbose_name="Enable Daily Performance")

    # Attendance correction & performance impact policy
    max_free_corrections_per_month = models.PositiveIntegerField(
        default=2,
        help_text="Monthly free attendance corrections before performance warning applies",
    )
    correction_penalty_points = models.FloatField(
        default=0.5,
        help_text="Estimated performance score impact per extra correction",
    )
    count_rejected_corrections = models.BooleanField(
        default=False,
        help_text="Whether rejected correction requests count toward the monthly limit",
    )

    def __str__(self):
        return f"Settings for {self.organization.name}"


class EmployeeProfileChangeRequest(models.Model):
    """
    Tracks self-edit requests from employees for the three allowed contact fields.
    Admin must approve before the value is written to the Employee model.
    """
    ALLOWED_FIELDS = (
        ('phone_no', 'Phone Number'),
        ('personal_email', 'Personal Email'),
        ('emergency_phone_number', 'Emergency Contact'),
    )
    STATUS_CHOICES = (
        ('pending', 'Pending'),
        ('approved', 'Approved'),
        ('rejected', 'Rejected'),
    )

    employee = models.ForeignKey(
        Employee, on_delete=models.CASCADE, related_name='profile_change_requests'
    )
    field_name = models.CharField(max_length=100, choices=ALLOWED_FIELDS)
    old_value = models.CharField(max_length=500, null=True, blank=True)
    new_value = models.CharField(max_length=500)
    status = models.CharField(max_length=20, choices=STATUS_CHOICES, default='pending')
    admin_note = models.TextField(null=True, blank=True)
    reviewed_by = models.ForeignKey(
        User, on_delete=models.SET_NULL, null=True, blank=True,
        related_name='reviewed_profile_changes'
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ['-created_at']

    def __str__(self):
        return f"{self.employee} requests {self.field_name} change ({self.status})"

    def apply(self):
        """Apply the new_value to the employee model. Call only on approval."""
        if self.field_name in ('phone_no', 'personal_email', 'emergency_phone_number'):
            setattr(self.employee, self.field_name, self.new_value)
            self.employee.save(update_fields=[self.field_name])

