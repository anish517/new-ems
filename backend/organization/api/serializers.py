import time
import base64
import uuid
from django.core.files.base import ContentFile
from rest_framework import serializers

from authentication.api.serializers import AccountSerializer
from organization.models import (
    BankDetail,
    Document,
    Employee,
    EmployeeAnalysisReport,
    NationalIdDetail,
    OrganizationFile,
    Organization,
    OrganizationSettings,
    Department,
    OrganizationFolder,
    Post,
    Address,
    Qualification,
    EmployeeProfileChangeRequest,
)


class DepartmentSerializer(serializers.ModelSerializer):
    class Meta:
        model = Department
        fields = '__all__'


class PostSerializer(serializers.ModelSerializer):
    department = serializers.PrimaryKeyRelatedField(
        queryset=Department.objects.all(), required=False, allow_null=True
    )

    class Meta:
        model = Post
        fields = '__all__'

    def create(self, validated_data):
        if not validated_data.get('department'):
            dept = Department.objects.first()
            if not dept:
                from organization.models import Organization
                org = Organization.objects.first()
                dept = Department.objects.create(department_name='General', organization=org)
            validated_data['department'] = dept
        title = validated_data.get('title', '').strip()
        existing = Post.objects.filter(title__iexact=title).first()
        if existing:
            return existing
        return super().create(validated_data)


class OrganizationSerializer(serializers.ModelSerializer):
    class Meta:
        model = Organization
        fields = ["id", "name"]  # Only include necessary fields


class OrganizationFolderSerializer(serializers.ModelSerializer):
    class Meta:
        model = OrganizationFolder
        fields = ["id", "title"]  # Customize fields as needed


class OrganizationFileSerializer(serializers.ModelSerializer):
    organization = OrganizationSerializer()  # Nest the serializer
    folder = OrganizationFolderSerializer()  # Nest the serializer

    class Meta:
        model = OrganizationFile
        fields = ["id", "title", "description",
                  "file", "organization", "folder"]


class OrganizationFileSerializer(serializers.ModelSerializer):
    file_size = serializers.SerializerMethodField()

    class Meta:
        model = OrganizationFile
        fields = [
            "id",
            "title",
            "description",
            "file",
            "organization",
            "folder",
            "file_size",
        ]
        depth = 1

    def get_file_size(self, obj):
        if obj.file and hasattr(obj.file, "size"):
            size = obj.file.size
            for unit in ["bytes", "KB", "MB", "GB", "TB"]:
                if size < 1024.0:
                    return f"{size:.2f} {unit}"
                size /= 1024.0
        return None


class EmployeeSerializer(serializers.ModelSerializer):
    user = AccountSerializer()
    post = serializers.PrimaryKeyRelatedField(queryset=Post.objects.all())
    date_of_birth = serializers.CharField(
        required=True, allow_null=True, style={"input_type": "password"}
    )
    date_of_joining = serializers.CharField(
        required=False, allow_null=True, allow_blank=True
    )
    department_name = serializers.SerializerMethodField()
    designation_title = serializers.SerializerMethodField()
    employee_code = serializers.SerializerMethodField()
    address = serializers.SerializerMethodField()

    class Meta:
        model = Employee
        fields = [
            "id",
            "id_prefix",
            "employee_code",
            "user",
            "post",
            "gender",
            "marital_status",
            "pan_number",
            "date_of_birth",
            "date_of_joining",
            "father_name",
            "grandfather_name",
            "blood_group",
            "emergency_phone_number",
            "phone_no",
            "official_email",
            "personal_email",
            "is_active",
            "is_in_provision",
            "employee_type",
            "department_name",
            "designation_title",
            "address",
        ]

    def get_employee_code(self, obj):
        return obj.get_id

    def get_address(self, obj):
        try:
            return AddressSerializer(obj.address.all(), many=True).data
        except Exception:
            return []

    def get_department_name(self, obj):
        return obj.post.department.department_name if obj.post and obj.post.department else None

    def get_designation_title(self, obj):
        return obj.post.title if obj.post else None

    def create(self, validated_data):
        user_data = validated_data.pop("user")
        account_serializer = AccountSerializer(data=user_data)
        account_serializer.is_valid(raise_exception=True)
        account = account_serializer.save()
        employee = Employee.objects.create(user=account, **validated_data)
        return employee

    def update(self, instance, validated_data):
        user_data = validated_data.pop("user", None)
        if user_data:
            account_serializer = AccountSerializer(
                instance.user, data=user_data, partial=True
            )
            account_serializer.is_valid(raise_exception=True)
            account_serializer.save()

        updated_emp = super().update(instance, validated_data)
        if "is_active" in validated_data and instance.user:
            instance.user.is_active = updated_emp.is_active
            instance.user.save(update_fields=["is_active"])
        return updated_emp


class AddressSerializer(serializers.ModelSerializer):
    street = serializers.CharField(required=False, allow_blank=True, allow_null=True)
    district = serializers.CharField(required=False, allow_blank=True, allow_null=True)
    state = serializers.CharField(required=False, allow_blank=True, allow_null=True)
    type = serializers.CharField(required=False, allow_blank=True, allow_null=True)

    class Meta:
        model = Address
        fields = "__all__"


class NationalIDDetailSerializer(serializers.ModelSerializer):
    class Meta:
        model = NationalIdDetail
        fields = "__all__"


class QualificationSerializer(serializers.ModelSerializer):
    class Meta:
        model = Qualification
        fields = "__all__"


class BankDetailSerializer(serializers.ModelSerializer):
    class Meta:
        model = BankDetail
        fields = "__all__"


class Base64FileField(serializers.FileField):
    def to_internal_value(self, data):
        if isinstance(data, str) and data.startswith("data:"):
            format, file_str = data.split(";base64,")
            ext = format.split("/")[-1]
            file_name = f"{uuid.uuid4()}.{ext}"
            data = ContentFile(base64.b64decode(file_str), name=file_name)
        return super().to_internal_value(data)


class DocumentSerializer(serializers.ModelSerializer):

    file = serializers.FileField(required=False, allow_null=True)

    class Meta:
        model = Document
        fields = ["id", "employee", "name", "file"]


class EmployeeAnalysisReportSerializer(serializers.ModelSerializer):
    analysis_score = serializers.ReadOnlyField()

    class Meta:
        model = EmployeeAnalysisReport
        fields = [
            "organization",
            "employee",
            "date",
            "task_score",
            "attendance_score",
            "analysis_score",
        ]


class OrganizationSettingsSerializer(serializers.ModelSerializer):
    class Meta:
        model = OrganizationSettings
        fields = [
            "id",
            "organization",
            "office_latitude",
            "office_longitude",
            "allowed_attendance_radius",
            "enable_in_office_attendance",
            "enable_remote_attendance",
            "checkout_mode",
            "enforce_check_in_window",
            "check_in_time",
            "check_out_time",
            "overtime_enabled",
            "overtime_policy_mode",
            "overtime_checkin_grace_minutes",
            "overtime_grace_minutes",
            "deduct_breaks_from_overtime",
            "require_overtime_approval",
            "max_daily_break_minutes",
            "enable_daily_performance",
            "max_free_corrections_per_month",
            "correction_penalty_points",
            "count_rejected_corrections",
        ]

    def validate_max_free_corrections_per_month(self, value):
        if value is not None and value < 0:
            raise serializers.ValidationError("Monthly free corrections limit cannot be negative.")
        return value

    def validate_correction_penalty_points(self, value):
        if value is not None and value < 0:
            raise serializers.ValidationError("Correction penalty points cannot be negative.")
        return value

    def validate_overtime_grace_minutes(self, value):
        if value is not None and value < 0:
            raise serializers.ValidationError("Overtime grace minutes cannot be negative.")
        return value

    def validate_overtime_checkin_grace_minutes(self, value):
        if value is not None and (value < 0 or value > 180):
            raise serializers.ValidationError("Overtime check-in grace minutes must be between 0 and 180.")
        return value

    def validate_max_daily_break_minutes(self, value):
        if value is not None and value < 0:
            raise serializers.ValidationError("Daily break threshold cannot be negative.")
        return value

    def validate(self, attrs):
        instance = getattr(self, "instance", None)
        checkout_mode = attrs.get(
            "checkout_mode",
            instance.checkout_mode if instance is not None else "manual",
        )
        enforce_window = attrs.get(
            "enforce_check_in_window",
            instance.enforce_check_in_window if instance is not None else False,
        )
        check_in_time = attrs.get(
            "check_in_time",
            instance.check_in_time if instance is not None else None,
        )
        check_out_time = attrs.get(
            "check_out_time",
            instance.check_out_time if instance is not None else None,
        )

        if enforce_window and (not check_in_time or not check_out_time):
            raise serializers.ValidationError(
                "Both Check-In Time and Check-Out Time are required when enforcing the check-in window."
            )
        if checkout_mode == "auto" and (not check_in_time or not check_out_time):
            raise serializers.ValidationError(
                "Both Check-In Time and Check-Out Time are required when Auto Mode is enabled."
            )
        if check_in_time and check_out_time and check_out_time <= check_in_time:
            raise serializers.ValidationError(
                {"check_out_time": "Check-Out Time must be later than Check-In Time."}
            )
        return attrs


class EmployeeProfileChangeRequestSerializer(serializers.ModelSerializer):
    employee_name = serializers.SerializerMethodField()
    employee_code = serializers.SerializerMethodField()
    employee_avatar = serializers.SerializerMethodField()
    field_label = serializers.CharField(source='get_field_name_display', read_only=True)
    status_display = serializers.CharField(source='get_status_display', read_only=True)
    reviewed_by_name = serializers.SerializerMethodField()

    class Meta:
        model = EmployeeProfileChangeRequest
        fields = [
            'id', 'employee', 'employee_name', 'employee_code', 'employee_avatar',
            'field_name', 'field_label',
            'old_value', 'new_value',
            'status', 'status_display',
            'admin_note', 'reviewed_by', 'reviewed_by_name',
            'created_at', 'updated_at',
        ]
        read_only_fields = ['employee', 'old_value', 'status', 'admin_note', 'reviewed_by', 'created_at', 'updated_at']

    def get_employee_name(self, obj):
        if obj.employee and obj.employee.user:
            fn = f"{obj.employee.user.first_name} {obj.employee.user.last_name}".strip()
            return fn if fn else (obj.employee.user.email or "Staff Member")
        return "Staff Member"

    def get_employee_code(self, obj):
        if obj.employee:
            return getattr(obj.employee, 'employee_id', '') or str(obj.employee.id)
        return ""

    def get_employee_avatar(self, obj):
        if obj.employee and obj.employee.user and obj.employee.user.profile_picture:
            try:
                return obj.employee.user.profile_picture.url
            except Exception:
                return None
        return None

    def get_reviewed_by_name(self, obj):
        if obj.reviewed_by:
            fn = f"{obj.reviewed_by.first_name} {obj.reviewed_by.last_name}".strip()
            return fn if fn else obj.reviewed_by.email
        return None

