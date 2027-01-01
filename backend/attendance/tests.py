from django.test import TestCase
from datetime import time
from nepali_datetime import date as nepali_date
from authentication.models import Account
from organization.models import Organization, Department, Post, Employee
from attendance.models import Attendance, CheckInOut, RemoteWorkPermission, RemoteWorkRequest, AttendanceCorrectionRequest
from rest_framework.test import APIClient
from rest_framework import status


class AttendanceTests(TestCase):
    def setUp(self):
        # Create hierarchy
        self.org = Organization.objects.create(name="Test Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Engineering")
        self.post = Post.objects.create(department=self.dept, title="Developer")
        
        # Create Employee
        self.user = Account.objects.create(email="user@test.com", first_name="Test", last_name="User")
        self.emp = Employee.objects.create(user=self.user, post=self.post)

    def test_check_in_and_check_out_creation(self):
        """
        Test that attendance and its check-in/out records can be created successfully,
        and total working hours are calculated correctly.
        """
        attendance = Attendance.objects.create(
            organization=self.org,
            employee=self.emp,
            date=nepali_date(2080, 1, 1),
            is_remote=False
        )
        
        # Add a check-in at 9:00 AM and check-out at 5:00 PM
        CheckInOut.objects.create(
            attendance=attendance,
            check_in=time(9, 0),
            check_out=time(17, 0)
        )
        
        self.assertTrue(attendance.has_checked_in())
        self.assertIsNotNone(attendance.check_out_timestamp())
        
        # 9 AM to 5 PM = 8 hours = 28800 seconds
        formatted_time, total_seconds = attendance.total_working_hours
        self.assertEqual(total_seconds, 28800)
        self.assertIn("8 hours", formatted_time)

    def test_remote_work_permission_geofence(self):
        """
        Test the geofence validation for remote work (50m radius).
        """
        base_lat = 27.7172
        base_lng = 85.3240
        
        RemoteWorkPermission.objects.filter(employee=self.emp).update(
            is_allowed=True,
            remote_lat=base_lat,
            remote_lng=base_lng
        )
        remote_perm = RemoteWorkPermission.objects.get(employee=self.emp)
        
        # Exact same location should return True
        self.assertTrue(remote_perm.has_perm(base_lat, base_lng))
        
        # Location roughly ~10m away
        self.assertTrue(remote_perm.has_perm(base_lat + 0.00005, base_lng + 0.00005))
        
        # Location ~1km away should fail
        self.assertFalse(remote_perm.has_perm(base_lat + 0.01, base_lng))
        
        # If is_allowed is False, should fail
        remote_perm.is_allowed = False
        remote_perm.save()
        self.assertFalse(remote_perm.has_perm(base_lat, base_lng))

        # Uninitialized (0, 0) coordinates should return False even if is_allowed=True
        remote_perm.is_allowed = True
        remote_perm.remote_lat = 0.0
        remote_perm.remote_lng = 0.0
        remote_perm.save()
        self.assertFalse(remote_perm.has_perm(0.0, 0.0))

    def test_end_to_end_remote_checkin_checkout_strict_50m_radius_and_403_status(self):
        """
        Verify end-to-end remote work geofencing on CheckIn and CheckOut:
        1. Outside office without remote permission -> HTTP 403 (not 401)
        2. Employee requests WFH -> /remote-work-permission/me/ shows has_pending_request=True
        3. Admin approves WFH -> RemoteWorkPermission active at (remote_lat, remote_lng)
        4. CheckIn > 50m from approved remote spot -> HTTP 403
        5. CheckIn <= 50m from approved remote spot -> HTTP 200 (is_remote=True)
        6. CheckOut > 50m from approved remote spot -> HTTP 403
        7. CheckOut <= 50m from approved remote spot -> HTTP 200 (is_remote=True)
        8. Disabling OrganizationSettings.enable_remote_attendance blocks remote check-in with HTTP 403
        """
        from organization.models import OrganizationSettings

        admin_user = Account.objects.create(
            email="remote.admin@test.com", first_name="Remote", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(admin_user)

        # Configure office at Kathmandu Durbar Square (27.7042, 85.3067) with 100m radius
        org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=27.7042,
            office_longitude=85.3067,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
        )

        # Employee's remote home spot at Lazimpat (27.7215, 85.3206) ~2.3km from office
        home_lat, home_lng = 27.7215, 85.3206
        cafe_lat, cafe_lng = 27.7300, 85.3300  # ~1.3km away from home (> 50m)

        client = APIClient()
        client.force_authenticate(user=self.user)

        # 1. Outside office without remote approval -> 403 Forbidden (not 401)
        res_no_perm = client.post('/api/attendance/check-in/', {
            'latitude': home_lat,
            'longitude': home_lng,
        })
        self.assertEqual(res_no_perm.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('office radius', res_no_perm.data['error'].lower())

        # 2. Employee submits WFH request at home coordinates
        today_bs_str = str(nepali_date.today())
        req_res = client.post('/api/attendance/remote-requests/', {
            'latitude': home_lat,
            'longitude': home_lng,
            'from_date': today_bs_str,
            'to_date': today_bs_str,
            'reason': 'Working from home office',
        })
        self.assertEqual(req_res.status_code, status.HTTP_201_CREATED)
        req_id = req_res.data['id']

        me_pending = client.get('/api/attendance/remote-work-permission/me/')
        self.assertEqual(me_pending.status_code, status.HTTP_200_OK)
        self.assertFalse(me_pending.data['has_remote_permission'])
        self.assertTrue(me_pending.data['has_pending_request'])
        self.assertEqual(me_pending.data['pending_request']['id'], req_id)

        # 3. Admin approves WFH request
        client.force_authenticate(user=admin_user)
        app_res = client.post(f'/api/attendance/remote-requests/{req_id}/action/', {
            'status': 'approved',
        })
        self.assertEqual(app_res.status_code, status.HTTP_200_OK)

        # Verify /me/ now shows active remote permission and no pending request
        client.force_authenticate(user=self.user)
        me_approved = client.get('/api/attendance/remote-work-permission/me/')
        self.assertTrue(me_approved.data['has_remote_permission'])
        self.assertFalse(me_approved.data['has_pending_request'])
        self.assertAlmostEqual(me_approved.data['remote_lat'], home_lat, places=4)

        # 4. Employee tries to check in from a cafe (> 50m from approved remote spot) -> 403 Forbidden
        res_out_of_50m = client.post('/api/attendance/check-in/', {
            'latitude': cafe_lat,
            'longitude': cafe_lng,
        })
        self.assertEqual(res_out_of_50m.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('50m radius', res_out_of_50m.data['error'].lower())

        # 5. Employee checks in within 50m (~10m) of approved remote home spot -> 200 OK, is_remote=True
        res_valid_ci = client.post('/api/attendance/check-in/', {
            'latitude': home_lat + 0.00005,
            'longitude': home_lng + 0.00005,
        })
        self.assertEqual(res_valid_ci.status_code, status.HTTP_200_OK)
        self.assertTrue(res_valid_ci.data['is_remote'])

        # 6. Employee tries to check out from a cafe (> 50m from approved remote spot) -> 403 Forbidden
        res_bad_co = client.post('/api/attendance/check-out/', {
            'latitude': cafe_lat,
            'longitude': cafe_lng,
        })
        self.assertEqual(res_bad_co.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('50m radius', res_bad_co.data['error'].lower())

        # 7. Employee checks out within 50m of approved remote home spot -> 200 OK
        res_valid_co = client.post('/api/attendance/check-out/', {
            'latitude': home_lat + 0.00004,
            'longitude': home_lng + 0.00004,
        })
        self.assertEqual(res_valid_co.status_code, status.HTTP_200_OK)
        self.assertTrue(res_valid_co.data['is_remote'])

        # 8. Disabling global remote attendance master switch blocks remote check-in even with permission
        org_settings.enable_remote_attendance = False
        org_settings.save()
        res_master_off = client.post('/api/attendance/check-in/', {
            'latitude': home_lat,
            'longitude': home_lng,
        })
        self.assertEqual(res_master_off.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('disabled', res_master_off.data['error'].lower())


class AttendanceAdminRestrictionTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.org = Organization.objects.create(name="Test Org")
        self.dept = Department.objects.create(organization=self.org, department_name="IT")
        self.post = Post.objects.create(department=self.dept, title="Analyst")

        self.admin_user = Account.objects.create(
            email="admin@attendance.test", first_name="Admin", last_name="Boss", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="emp@attendance.test", first_name="Staff", last_name="Member"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

    def test_admin_cannot_clock_in(self):
        """Admin cannot perform employee clock in."""
        self.client.force_authenticate(user=self.admin_user)
        res = self.client.post('/api/attendance/check-in/', {
            'latitude': 27.7172,
            'longitude': 85.3240,
        })
        self.assertEqual(res.status_code, 403)
        self.assertIn("reserved for employee staff members only", res.data.get('error', ''))

    def test_admin_cannot_clock_out(self):
        """Admin cannot perform employee clock out."""
        self.client.force_authenticate(user=self.admin_user)
        res = self.client.post('/api/attendance/check-out/', {
            'latitude': 27.7172,
            'longitude': 85.3240,
        })
        self.assertEqual(res.status_code, 403)
        self.assertIn("reserved for employee staff members only", res.data.get('error', ''))

    def test_admin_cannot_request_wfh(self):
        """Admin cannot submit WFH request."""
        self.client.force_authenticate(user=self.admin_user)
        res = self.client.post('/api/attendance/remote-requests/', {
            'latitude': 27.7172,
            'longitude': 85.3240,
            'reason': 'Want WFH',
        })
        self.assertEqual(res.status_code, 403)
        self.assertIn("reserved for employee staff members only", res.data.get('error', ''))

    def test_admin_cannot_submit_correction_request(self):
        """Admin cannot submit correction request."""
        self.client.force_authenticate(user=self.admin_user)
        res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2080-01-01',
            'requested_check_in': '09:00:00',
            'requested_check_out': '17:00:00',
            'reason': 'Forgot to clock in',
        })
        self.assertEqual(res.status_code, 403)

    def test_employee_can_request_wfh_and_admin_approve(self):
        """Employee can request WFH, and Admin can approve it."""
        self.client.force_authenticate(user=self.emp_user)
        today_bs_str = str(nepali_date.today())
        res = self.client.post('/api/attendance/remote-requests/', {
            'latitude': 27.7172,
            'longitude': 85.3240,
            'from_date': today_bs_str,
            'to_date': today_bs_str,
            'reason': 'Work from home due to travel',
        })
        self.assertEqual(res.status_code, status.HTTP_201_CREATED)
        req_id = res.data['id']

        # Admin approves
        self.client.force_authenticate(user=self.admin_user)
        approve_res = self.client.post(f'/api/attendance/remote-requests/{req_id}/action/', {
            'status': 'approved'
        })
        self.assertEqual(approve_res.status_code, status.HTTP_200_OK)
        req_obj = RemoteWorkRequest.objects.get(id=req_id)
        self.assertEqual(req_obj.status, 'approved')

    def test_employee_can_submit_correction_and_admin_approve(self):
        """Employee can submit correction request, and Admin can approve it."""
        self.client.force_authenticate(user=self.emp_user)
        res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2080-01-05',
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'System network error on clock-in',
        })
        self.assertEqual(res.status_code, status.HTTP_201_CREATED)
        corr_id = res.data['id']

        # Admin approves
        self.client.force_authenticate(user=self.admin_user)
        action_res = self.client.patch(f'/api/attendance/correction-requests/{corr_id}/action/', {
            'status': 'approved',
            'admin_note': 'Verified with manager'
        })
        self.assertEqual(action_res.status_code, status.HTTP_200_OK)
        corr_obj = AttendanceCorrectionRequest.objects.get(id=corr_id)
        self.assertEqual(corr_obj.status, 'approved')
        # Check Attendance record created
        attendance = Attendance.objects.filter(employee=self.emp, date=nepali_date(2080, 1, 5)).first()
        self.assertIsNotNone(attendance)
        self.assertEqual(attendance.check_ins_outs.count(), 1)


class NepaliCalendarAttendanceDateTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.org = Organization.objects.create(name="Calendar Test Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Ops")
        self.post = Post.objects.create(department=self.dept, title="Engineer")
        self.emp_user = Account.objects.create(
            email="cal.emp@test.com", first_name="Cal", last_name="Emp"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

    def test_bs_2082_and_2083_official_calendar_alignment(self):
        """Backend nepali_datetime matches official BS calendar & Flutter nepali_utils."""
        import datetime as _dt
        import nepali_datetime
        from calendar_app.utilities import total_days_in_month

        # Month lengths for BS 2083
        self.assertEqual(total_days_in_month(2083, 6), 31)   # Asoj
        self.assertEqual(total_days_in_month(2083, 7), 30)   # Kartik
        self.assertEqual(total_days_in_month(2083, 8), 29)   # Mangsir
        self.assertEqual(total_days_in_month(2083, 9), 30)   # Poush
        self.assertEqual(total_days_in_month(2083, 10), 29)  # Magh
        self.assertEqual(total_days_in_month(2100, 12), 31)  # MAXYEAR boundary

        expected_pairs = [
            (_dt.date(2025, 10, 17), nepali_date(2082, 6, 31)),
            (_dt.date(2025, 11, 17), nepali_date(2082, 8, 1)),
            (_dt.date(2026, 4, 14), nepali_date(2083, 1, 1)),
            (_dt.date(2026, 10, 17), nepali_date(2083, 6, 31)),
            (_dt.date(2026, 11, 16), nepali_date(2083, 7, 30)),
            (_dt.date(2026, 11, 17), nepali_date(2083, 8, 1)),
            (_dt.date(2026, 11, 18), nepali_date(2083, 8, 2)),
            (_dt.date(2026, 11, 19), nepali_date(2083, 8, 3)),
            (_dt.date(2026, 12, 15), nepali_date(2083, 8, 29)),
            (_dt.date(2026, 12, 16), nepali_date(2083, 9, 1)),
            (_dt.date(2027, 1, 14), nepali_date(2083, 9, 30)),
            (_dt.date(2027, 1, 15), nepali_date(2083, 10, 1)),
            (_dt.date(2027, 4, 14), nepali_date(2084, 1, 1)),
        ]
        for ad, bs in expected_pairs:
            self.assertEqual(nepali_datetime.date.from_datetime_date(ad), bs)
            self.assertEqual(bs.to_datetime_date(), ad)
            self.assertEqual(bs.weekday(), (ad.weekday() + 1) % 7)

    def test_full_calendar_range_monotonic_and_weekday_consistent(self):
        """Every year from 1975..2100 round-trips cleanly between AD and BS."""
        import datetime as _dt
        import nepali_datetime
        from calendar_app.utilities import total_days_in_month

        for year in range(nepali_datetime.MINYEAR, nepali_datetime.MAXYEAR + 1):
            first_bs = nepali_date(year, 1, 1)
            first_ad = first_bs.to_datetime_date()
            self.assertEqual(nepali_datetime.date.from_datetime_date(first_ad), first_bs)
            self.assertEqual(first_bs.weekday(), (first_ad.weekday() + 1) % 7)

            last_day = total_days_in_month(year, 12)
            last_bs = nepali_date(year, 12, last_day)
            last_ad = last_bs.to_datetime_date()
            self.assertEqual(nepali_datetime.date.from_datetime_date(last_ad), last_bs)
            if year < nepali_datetime.MAXYEAR:
                next_first_ad = nepali_date(year + 1, 1, 1).to_datetime_date()
                self.assertEqual(next_first_ad - last_ad, _dt.timedelta(days=1))

    def test_attendance_list_and_present_days_use_accurate_mangsir_2083_dates(self):
        """Nov 16 (Kartik 30) stays in Kartik; Nov 17-19 show as Mangsir 1-3."""
        import datetime as _dt
        import nepali_datetime

        for ad in (
            _dt.date(2026, 11, 16),  # 2083-07-30 (Kartik 30)
            _dt.date(2026, 11, 17),  # 2083-08-01 (Mangsir 1)
            _dt.date(2026, 11, 18),  # 2083-08-02 (Mangsir 2)
            _dt.date(2026, 11, 19),  # 2083-08-03 (Mangsir 3)
        ):
            att = Attendance.objects.create(
                organization=self.org,
                employee=self.emp,
                date=nepali_datetime.date.from_datetime_date(ad),
            )
            CheckInOut.objects.create(attendance=att, check_in=time(9, 30))

        self.client.force_authenticate(user=self.emp_user)

        mangsir_res = self.client.get('/api/attendance/list/?nepali_year=2083&nepali_month=8')
        self.assertEqual(mangsir_res.status_code, status.HTTP_200_OK)
        mangsir_dates = [row['date'] for row in mangsir_res.data['results']]
        self.assertEqual(mangsir_dates, ['2083-08-03', '2083-08-02', '2083-08-01'])

        kartik_res = self.client.get('/api/attendance/list/?nepali_year=2083&nepali_month=7')
        self.assertEqual(kartik_res.status_code, status.HTTP_200_OK)
        kartik_dates = [row['date'] for row in kartik_res.data['results']]
        self.assertEqual(kartik_dates, ['2083-07-30'])

        stats_res = self.client.get(
            f'/api/attendance/total-working-hour/{self.emp.id}/?nepali_year=2083&nepali_month=8'
        )
        self.assertEqual(stats_res.status_code, status.HTTP_200_OK)
        self.assertEqual(stats_res.data['total_no_of_days_present'], 3)

    def test_correction_request_accepts_31_asoj_2083(self):
        """Asoj 31, 2083 (previously invalid in nepali-datetime 1.0.8.2) is accepted."""
        self.client.force_authenticate(user=self.emp_user)
        res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-06-31',
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'Check-in on Asoj 31',
        })
        self.assertEqual(res.status_code, status.HTTP_201_CREATED)
        self.assertEqual(res.data['requested_date'], '2083-06-31')

    def test_correction_request_rejects_future_date_and_allows_today(self):
        """Correction requests block future BS dates and allow today/past dates."""
        import datetime as _dt
        import nepali_datetime

        today = nepali_datetime.date.today()
        tomorrow = today + _dt.timedelta(days=1)

        self.client.force_authenticate(user=self.emp_user)

        # Future date must be rejected
        future_res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': str(tomorrow),
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'Future date attempt',
        })
        self.assertEqual(future_res.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertIn('requested_date', future_res.data)
        self.assertIn('future date', str(future_res.data['requested_date']).lower())

        # Invalid BS date (Mangsir 30, 2083 does not exist) must be rejected
        invalid_res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-08-30',
            'requested_check_in': '09:30:00',
            'reason': 'Invalid date attempt',
        })
        self.assertEqual(invalid_res.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertIn('requested_date', invalid_res.data)

        # Today must be allowed
        today_res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': str(today),
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'Missed check-out today',
        })
        self.assertEqual(today_res.status_code, status.HTTP_201_CREATED)
        self.assertEqual(today_res.data['requested_date'], str(today))

    def test_admin_cannot_approve_future_correction_request_but_can_reject(self):
        """Admin cannot approve a pre-existing future-dated request, but can reject it."""
        import datetime as _dt
        import nepali_datetime

        admin_user = Account.objects.create(
            email="cal.admin@test.com", first_name="Cal", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(admin_user)

        tomorrow = nepali_datetime.date.today() + _dt.timedelta(days=1)
        req_obj = AttendanceCorrectionRequest.objects.create(
            employee=self.emp,
            requested_date=tomorrow,
            requested_check_in=time(9, 30),
            requested_check_out=time(17, 30),
            reason='Pre-existing future request',
        )

        self.client.force_authenticate(user=admin_user)
        approve_res = self.client.patch(f'/api/attendance/correction-requests/{req_obj.id}/action/', {
            'status': 'approved',
        })
        self.assertEqual(approve_res.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertIn('future date', str(approve_res.data.get('error', '')).lower())

        reject_res = self.client.patch(f'/api/attendance/correction-requests/{req_obj.id}/action/', {
            'status': 'rejected',
            'admin_note': 'Future date not allowed',
        })
        self.assertEqual(reject_res.status_code, status.HTTP_200_OK)


class AttendanceCorrectionPerformancePolicyTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.org = Organization.objects.create(name="Policy Test Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Engineering")
        self.post = Post.objects.create(department=self.dept, title="Developer")

        self.admin_user = Account.objects.create(
            email="policy.admin@test.com", first_name="Policy", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="policy.emp@test.com", first_name="Policy", last_name="Emp"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

    def test_org_settings_correction_policy_defaults_and_admin_update(self):
        self.client.force_authenticate(user=self.emp_user)
        get_res = self.client.get('/api/organization/settings/')
        self.assertEqual(get_res.status_code, status.HTTP_200_OK)
        self.assertEqual(get_res.data['max_free_corrections_per_month'], 2)
        self.assertEqual(get_res.data['correction_penalty_points'], 0.5)
        self.assertFalse(get_res.data['count_rejected_corrections'])

        # Non-admin employee cannot PATCH settings
        emp_patch = self.client.patch('/api/organization/settings/', {
            'max_free_corrections_per_month': 10,
        }, format='json')
        self.assertEqual(emp_patch.status_code, status.HTTP_403_FORBIDDEN)

        # Admin can update settings
        self.client.force_authenticate(user=self.admin_user)
        admin_patch = self.client.patch('/api/organization/settings/', {
            'max_free_corrections_per_month': 3,
            'correction_penalty_points': 1.0,
            'count_rejected_corrections': True,
        }, format='json')
        self.assertEqual(admin_patch.status_code, status.HTTP_200_OK)
        self.assertEqual(admin_patch.data['max_free_corrections_per_month'], 3)
        self.assertEqual(admin_patch.data['correction_penalty_points'], 1.0)
        self.assertTrue(admin_patch.data['count_rejected_corrections'])

    def test_monthly_summary_and_warning_trigger_threshold(self):
        self.client.force_authenticate(user=self.emp_user)

        # 0 requests in Mangsir 2083 (month 8)
        s0 = self.client.get('/api/attendance/correction-requests/monthly-summary/?nepali_year=2083&nepali_month=8')
        self.assertEqual(s0.status_code, status.HTTP_200_OK)
        self.assertEqual(s0.data['count'], 0)
        self.assertEqual(s0.data['max_free'], 2)
        self.assertFalse(s0.data['will_exceed_on_next'])
        self.assertFalse(s0.data['exceeds_limit'])
        self.assertIsNone(s0.data['warning_message'])

        # 1st request
        r1 = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-08-01',
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'Correction 1',
        })
        self.assertEqual(r1.status_code, status.HTTP_201_CREATED)
        self.assertEqual(r1.data['monthly_correction_count'], 1)
        self.assertFalse(r1.data['exceeds_monthly_limit'])
        self.assertIsNone(r1.data['performance_warning'])

        # 2nd request (reaches free limit = 2)
        r2 = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-08-02',
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'Correction 2',
        })
        self.assertEqual(r2.status_code, status.HTTP_201_CREATED)
        self.assertEqual(r2.data['monthly_correction_count'], 2)
        self.assertFalse(r2.data['exceeds_monthly_limit'])

        # Summary before 3rd request MUST warn (will_exceed_on_next = True)
        s2 = self.client.get('/api/attendance/correction-requests/monthly-summary/?nepali_year=2083&nepali_month=8')
        self.assertEqual(s2.data['count'], 2)
        self.assertTrue(s2.data['will_exceed_on_next'])
        self.assertFalse(s2.data['exceeds_limit'])
        self.assertEqual(s2.data['next_estimated_penalty'], 0.5)
        self.assertIsNotNone(s2.data['warning_message'])
        self.assertIn('performance score', s2.data['warning_message'].lower())

        # 3rd request (exceeds limit)
        r3 = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-08-03',
            'requested_check_in': '09:30:00',
            'requested_check_out': '17:30:00',
            'reason': 'Correction 3',
        })
        self.assertEqual(r3.status_code, status.HTTP_201_CREATED)
        self.assertEqual(r3.data['monthly_correction_count'], 3)
        self.assertTrue(r3.data['exceeds_monthly_limit'])
        self.assertEqual(r3.data['estimated_penalty'], 0.5)
        self.assertIsNotNone(r3.data['performance_warning'])

        # Different month (Kartik 2083, month 7) is isolated with count = 0
        s_other = self.client.get('/api/attendance/correction-requests/monthly-summary/?nepali_year=2083&nepali_month=7')
        self.assertEqual(s_other.data['count'], 0)
        self.assertFalse(s_other.data['will_exceed_on_next'])

    def test_rejected_corrections_excluded_by_default_and_included_when_enabled(self):
        req1 = AttendanceCorrectionRequest.objects.create(
            employee=self.emp,
            requested_date=nepali_date(2083, 8, 1),
            reason='Pending req',
            status='pending',
        )
        req2 = AttendanceCorrectionRequest.objects.create(
            employee=self.emp,
            requested_date=nepali_date(2083, 8, 2),
            reason='Rejected req',
            status='rejected',
        )

        self.client.force_authenticate(user=self.emp_user)
        s_default = self.client.get('/api/attendance/correction-requests/monthly-summary/?nepali_year=2083&nepali_month=8')
        self.assertEqual(s_default.data['count'], 1)
        self.assertFalse(s_default.data['will_exceed_on_next'])

        # Enable count_rejected_corrections as Admin
        self.client.force_authenticate(user=self.admin_user)
        self.client.patch('/api/organization/settings/', {'count_rejected_corrections': True}, format='json')

        self.client.force_authenticate(user=self.emp_user)
        s_included = self.client.get('/api/attendance/correction-requests/monthly-summary/?nepali_year=2083&nepali_month=8')
        self.assertEqual(s_included.data['count'], 2)
        self.assertTrue(s_included.data['will_exceed_on_next'])


class MultiSessionTodayStatusTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.org = Organization.objects.create(name="MultiSession Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Eng")
        self.post = Post.objects.create(department=self.dept, title="Engineer")
        self.emp_user = Account.objects.create(
            email="multisession.emp@test.com", first_name="Multi", last_name="Session"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

    def test_today_status_returns_active_session_checkin_time_after_checkout_and_recheckin(self):
        import datetime as py_dt
        from attendance.models import CheckInOut

        self.client.force_authenticate(user=self.emp_user)

        # Before any check-in today
        res0 = self.client.get('/api/attendance/today-status/')
        self.assertEqual(res0.status_code, status.HTTP_200_OK)
        self.assertFalse(res0.data['is_checked_in'])
        self.assertIsNone(res0.data['check_in_time'])
        self.assertIsNone(res0.data['first_check_in_time'])
        self.assertFalse(res0.data['has_checked_out_today'])
        self.assertEqual(res0.data['sessions_count'], 0)

        today = nepali_date.today()
        att = Attendance.objects.create(
            organization=self.org,
            employee=self.emp,
            date=today,
            check_in_lat=27.7172,
            check_in_lng=85.3240,
            is_remote=False,
        )

        # 1. Morning check-in at 10:00:00
        ci1 = CheckInOut.objects.create(
            attendance=att,
            check_in=py_dt.time(10, 0, 0),
        )
        res1 = self.client.get('/api/attendance/today-status/')
        self.assertEqual(res1.status_code, status.HTTP_200_OK)
        self.assertTrue(res1.data['is_checked_in'])
        self.assertEqual(res1.data['check_in_time'], '10:00:00')
        self.assertEqual(res1.data['first_check_in_time'], '10:00:00')
        self.assertFalse(res1.data['has_checked_out_today'])
        self.assertEqual(res1.data['sessions_count'], 1)

        # 2. Checkout at 17:00:00 (5:00 PM)
        ci1.check_out = py_dt.time(17, 0, 0)
        ci1.save()
        res2 = self.client.get('/api/attendance/today-status/')
        self.assertEqual(res2.status_code, status.HTTP_200_OK)
        self.assertFalse(res2.data['is_checked_in'])
        self.assertIsNone(res2.data['check_in_time'])
        self.assertEqual(res2.data['first_check_in_time'], '10:00:00')
        self.assertTrue(res2.data['has_checked_out_today'])
        self.assertEqual(res2.data['sessions_count'], 1)

        # 3. Evening re-check-in at 17:05:00 -> check_in_time MUST be 17:05:00, NOT 10:00:00!
        CheckInOut.objects.create(
            attendance=att,
            check_in=py_dt.time(17, 5, 0),
        )
        res3 = self.client.get('/api/attendance/today-status/')
        self.assertEqual(res3.status_code, status.HTTP_200_OK)
        self.assertTrue(res3.data['is_checked_in'])
        self.assertEqual(res3.data['check_in_time'], '17:05:00')
        self.assertEqual(res3.data['first_check_in_time'], '10:00:00')
        self.assertTrue(res3.data['has_checked_out_today'])
        self.assertEqual(res3.data['sessions_count'], 2)

        # 4. Attendance list history returns both sessions accurately
        list_res = self.client.get(f'/api/attendance/list/?employee={self.emp.id}')
        self.assertEqual(list_res.status_code, status.HTTP_200_OK)
        records = list_res.data['results'] if isinstance(list_res.data, dict) else list_res.data
        self.assertEqual(len(records), 1)
        self.assertEqual(
            records[0]['history'],
            [
                {'in': '10:00:00', 'out': '17:00:00', 'is_auto_checked_out': False, 'overtime_minutes': 0},
                {'in': '17:05:00', 'out': None, 'is_auto_checked_out': False, 'overtime_minutes': 0},
            ],
        )

    def test_live_elapsed_seconds_multi_session_today_and_past_day_missed_checkout(self):
        import datetime as py_dt
        from unittest.mock import patch
        import nepali_datetime
        from attendance.models import CheckInOut

        self.client.force_authenticate(user=self.emp_user)

        fixed_today = nepali_date(2083, 8, 24)
        fixed_yesterday = nepali_date(2083, 8, 23)
        fixed_now = nepali_datetime.datetime(2083, 8, 24, 14, 30, 0)  # 2:30:00 PM

        # Today: morning closed session 09:00-12:00 (3h = 10800s) + open afternoon session from 13:30 (1h = 3600s)
        today_att = Attendance.objects.create(
            organization=self.org,
            employee=self.emp,
            date=fixed_today,
            is_remote=False,
        )
        CheckInOut.objects.create(
            attendance=today_att,
            check_in=py_dt.time(9, 0, 0),
            check_out=py_dt.time(12, 0, 0),
        )
        CheckInOut.objects.create(
            attendance=today_att,
            check_in=py_dt.time(13, 30, 0),
            check_out=None,
        )

        # Yesterday: forgot to check out (open session from 09:30, 0 closed hours)
        past_att = Attendance.objects.create(
            organization=self.org,
            employee=self.emp,
            date=fixed_yesterday,
            is_remote=False,
        )
        CheckInOut.objects.create(
            attendance=past_att,
            check_in=py_dt.time(9, 30, 0),
            check_out=None,
        )

        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = fixed_now

            # 1. today-status/ returns cumulative elapsed = 3h + 1h = 14400s, completed = 10800s
            status_res = self.client.get('/api/attendance/today-status/')
            self.assertEqual(status_res.status_code, status.HTTP_200_OK)
            self.assertTrue(status_res.data['is_checked_in'])
            self.assertEqual(status_res.data['check_in_time'], '13:30:00')
            self.assertEqual(status_res.data['completed_seconds_today'], 10800)
            self.assertEqual(status_res.data['elapsed_seconds_today'], 14400)

            # 2. attendance/list/ flags today as active with live elapsed = 14400s (total_hours stays 3.0h closed)
            #    and flags yesterday as has_open_session=True, is_active_today=False (never ticks live)
            list_res = self.client.get(f'/api/attendance/list/?employee={self.emp.id}')
            self.assertEqual(list_res.status_code, status.HTTP_200_OK)
            records = list_res.data['results'] if isinstance(list_res.data, dict) else list_res.data
            by_date = {r['date']: r for r in records}

            today_row = by_date['2083-08-24']
            self.assertTrue(today_row['is_active_today'])
            self.assertTrue(today_row['has_open_session'])
            self.assertEqual(today_row['total_hours'], 3.0)
            self.assertEqual(today_row['completed_seconds'], 10800)
            self.assertEqual(today_row['live_elapsed_seconds'], 14400)

            past_row = by_date['2083-08-23']
            self.assertFalse(past_row['is_active_today'])
            self.assertTrue(past_row['has_open_session'])
            self.assertEqual(past_row['total_hours'], 0.0)
            self.assertEqual(past_row['completed_seconds'], 0)
            self.assertEqual(past_row['live_elapsed_seconds'], 0)


class DateBoundRemoteWorkTests(TestCase):
    """
    Tests for date-bound Remote Work (from_date -> to_date):
    1. Validation (required dates, to_date >= from_date, to_date >= today, duplicate pending guard)
    2. Active window (from_date <= today <= to_date) + strict 50m radius
    3. Future scheduled window (today < from_date) -> remote_status='scheduled', CheckIn 403
    4. Expired window (today > to_date) -> deterministic auto-revocation (is_allowed=False) & 403
    5. Admin permanent grant (from_date=None, to_date=None) remains active indefinitely
    """

    def setUp(self):
        from organization.models import OrganizationSettings

        self.client = APIClient()
        self.org = Organization.objects.create(name="WFH Date Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Product")
        self.post = Post.objects.create(department=self.dept, title="Engineer")

        self.admin_user = Account.objects.create(
            email="wfh.admin@test.com", first_name="WFH", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="wfh.emp@test.com", first_name="WFH", last_name="Staff"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

        # Office at Kathmandu Durbar Square (100m radius)
        self.org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=27.7042,
            office_longitude=85.3067,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
        )

        # Remote home location ~2.3km from office
        self.home_lat, self.home_lng = 27.7215, 85.3206
        self.far_lat, self.far_lng = 27.7350, 85.3350

    @staticmethod
    def _bs_offset(days: int) -> nepali_date:
        import datetime as _dt
        import nepali_datetime
        ad_today = nepali_date.today().to_datetime_date()
        return nepali_datetime.date.from_datetime_date(ad_today + _dt.timedelta(days=days))

    def test_request_date_validation_and_duplicate_pending_guard(self):
        """Missing dates, reversed range, past to_date, and duplicate pending requests return 400."""
        self.client.force_authenticate(user=self.emp_user)
        today = self._bs_offset(0)
        yesterday = self._bs_offset(-1)
        tomorrow = self._bs_offset(1)

        # Missing dates -> 400
        res_missing = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'reason': 'No dates supplied',
        })
        self.assertEqual(res_missing.status_code, status.HTTP_400_BAD_REQUEST)

        # Reversed range (to_date < from_date) -> 400
        res_reversed = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'from_date': str(tomorrow),
            'to_date': str(today),
            'reason': 'Reversed dates',
        })
        self.assertEqual(res_reversed.status_code, status.HTTP_400_BAD_REQUEST)

        # Past to_date (< today) -> 400
        res_past = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'from_date': str(yesterday),
            'to_date': str(yesterday),
            'reason': 'Yesterday WFH',
        })
        self.assertEqual(res_past.status_code, status.HTTP_400_BAD_REQUEST)

        # Valid request -> 201
        res_ok = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'from_date': str(today),
            'to_date': str(tomorrow),
            'reason': 'Valid 2-day WFH',
        })
        self.assertEqual(res_ok.status_code, status.HTTP_201_CREATED)
        self.assertEqual(res_ok.data['from_date'], str(today))
        self.assertEqual(res_ok.data['to_date'], str(tomorrow))

        # Second pending request while first is still pending -> 400
        res_dup = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'from_date': str(today),
            'to_date': str(tomorrow),
            'reason': 'Duplicate request',
        })
        self.assertEqual(res_dup.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertIn('pending', res_dup.data['error'].lower())

    def test_active_window_allows_within_50m_and_blocks_outside(self):
        """Approved active window grants remote_status='active' and enforces 50m radius."""
        today = self._bs_offset(0)
        tomorrow = self._bs_offset(1)

        self.client.force_authenticate(user=self.emp_user)
        req_res = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'from_date': str(today),
            'to_date': str(tomorrow),
            'reason': 'Home office work',
        })
        self.assertEqual(req_res.status_code, status.HTTP_201_CREATED)
        req_id = req_res.data['id']

        # Admin approves
        self.client.force_authenticate(user=self.admin_user)
        app_res = self.client.post(f'/api/attendance/remote-requests/{req_id}/action/', {
            'status': 'approved',
        })
        self.assertEqual(app_res.status_code, status.HTTP_200_OK)

        # /me/ returns active with exact dates
        self.client.force_authenticate(user=self.emp_user)
        me_res = self.client.get('/api/attendance/remote-work-permission/me/')
        self.assertEqual(me_res.status_code, status.HTTP_200_OK)
        self.assertTrue(me_res.data['has_remote_permission'])
        self.assertEqual(me_res.data['remote_status'], 'active')
        self.assertEqual(me_res.data['from_date'], str(today))
        self.assertEqual(me_res.data['to_date'], str(tomorrow))

        # Outside 50m -> 403
        res_far = self.client.post('/api/attendance/check-in/', {
            'latitude': self.far_lat,
            'longitude': self.far_lng,
        })
        self.assertEqual(res_far.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('50m radius', res_far.data['error'].lower())

        # Within 50m -> CheckIn + CheckOut succeed
        res_ci = self.client.post('/api/attendance/check-in/', {
            'latitude': self.home_lat + 0.00004,
            'longitude': self.home_lng + 0.00004,
        })
        self.assertEqual(res_ci.status_code, status.HTTP_200_OK)
        self.assertTrue(res_ci.data['is_remote'])

        res_co = self.client.post('/api/attendance/check-out/', {
            'latitude': self.home_lat + 0.00003,
            'longitude': self.home_lng + 0.00003,
        })
        self.assertEqual(res_co.status_code, status.HTTP_200_OK)
        self.assertTrue(res_co.data['is_remote'])

    def test_future_scheduled_window_is_scheduled_and_blocks_today(self):
        """Future WFH approval reports remote_status='scheduled' and blocks remote CheckIn today."""
        start_bs = self._bs_offset(2)
        end_bs = self._bs_offset(4)

        self.client.force_authenticate(user=self.emp_user)
        req_res = self.client.post('/api/attendance/remote-requests/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
            'from_date': str(start_bs),
            'to_date': str(end_bs),
            'reason': 'Scheduled trip WFH',
        })
        self.assertEqual(req_res.status_code, status.HTTP_201_CREATED)
        req_id = req_res.data['id']

        self.client.force_authenticate(user=self.admin_user)
        self.assertEqual(
            self.client.post(f'/api/attendance/remote-requests/{req_id}/action/', {'status': 'approved'}).status_code,
            status.HTTP_200_OK,
        )

        # /me/ returns remote_status='scheduled', has_remote_permission=False
        self.client.force_authenticate(user=self.emp_user)
        me_res = self.client.get('/api/attendance/remote-work-permission/me/')
        self.assertEqual(me_res.status_code, status.HTTP_200_OK)
        self.assertFalse(me_res.data['has_remote_permission'])
        self.assertEqual(me_res.data['remote_status'], 'scheduled')
        self.assertEqual(me_res.data['from_date'], str(start_bs))
        self.assertEqual(me_res.data['to_date'], str(end_bs))

        # Remote CheckIn today returns 403 mentioning scheduled dates
        ci_res = self.client.post('/api/attendance/check-in/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
        })
        self.assertEqual(ci_res.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('scheduled', ci_res.data['error'].lower())
        self.assertIn(str(start_bs), ci_res.data['error'])

    def test_expired_window_auto_revokes_in_db_and_blocks_checkin(self):
        """Once today > to_date, first CheckIn or /me/ auto-revokes is_allowed=False in DB."""
        past_from = self._bs_offset(-3)
        past_to = self._bs_offset(-1)

        perm, _ = RemoteWorkPermission.objects.get_or_create(employee=self.emp)
        perm.is_allowed = True
        perm.remote_lat = self.home_lat
        perm.remote_lng = self.home_lng
        perm.from_date = past_from
        perm.to_date = past_to
        perm.save()

        # CheckIn immediately triggers deterministic auto-revocation and returns 403
        self.client.force_authenticate(user=self.emp_user)
        ci_res = self.client.post('/api/attendance/check-in/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
        })
        self.assertEqual(ci_res.status_code, status.HTTP_403_FORBIDDEN)
        self.assertIn('expired', ci_res.data['error'].lower())

        perm.refresh_from_db()
        self.assertFalse(perm.is_allowed)

        # /me/ also reflects expired & has_remote_permission=False
        me_res = self.client.get('/api/attendance/remote-work-permission/me/')
        self.assertEqual(me_res.status_code, status.HTTP_200_OK)
        self.assertFalse(me_res.data['has_remote_permission'])
        self.assertEqual(me_res.data['remote_status'], 'expired')

        # Re-enable with past date and verify /me/ alone also auto-revokes DB
        perm.is_allowed = True
        perm.save(update_fields=['is_allowed'])
        me_res_2 = self.client.get('/api/attendance/remote-work-permission/me/')
        self.assertEqual(me_res_2.data['remote_status'], 'expired')
        perm.refresh_from_db()
        self.assertFalse(perm.is_allowed)

    def test_admin_permanent_wfh_stays_active_without_dates(self):
        """Admin granting remote GPS without dates creates permanent WFH (remote_status='active')."""
        self.client.force_authenticate(user=self.admin_user)
        set_res = self.client.post(f'/api/attendance/remote-work-permission/set/{self.emp.id}/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
        })
        self.assertEqual(set_res.status_code, status.HTTP_200_OK)
        self.assertEqual(set_res.data['remote_status'], 'active')
        self.assertIsNone(set_res.data['from_date'])
        self.assertIsNone(set_res.data['to_date'])

        # Admin permission list reports active & permanent
        list_res = self.client.get('/api/attendance/remote-work-permission/list/')
        self.assertEqual(list_res.status_code, status.HTTP_200_OK)
        emp_row = next(r for r in list_res.data if r['employee_id'] == self.emp.id)
        self.assertTrue(emp_row['has_remote_permission'])
        self.assertEqual(emp_row['remote_status'], 'active')
        self.assertIsNone(emp_row['from_date'])
        self.assertIsNone(emp_row['to_date'])

        # Employee can check in remotely
        self.client.force_authenticate(user=self.emp_user)
        ci_res = self.client.post('/api/attendance/check-in/', {
            'latitude': self.home_lat,
            'longitude': self.home_lng,
        })
        self.assertEqual(ci_res.status_code, status.HTTP_200_OK)
        self.assertTrue(ci_res.data['is_remote'])


class AttendanceScheduleAutoCheckoutOvertimeTests(TestCase):
    """
    Tests for Shift Schedule Window, Auto vs. Manual Check-Out Mode, and Overtime (+10 min grace):
    1. OrganizationSettings validation & Organization.opening_time/closing_time sync
    2. Check-In time window enforcement (both In-Office & Remote/WFH)
    3. Manual Check-Out & Overtime (+10m grace boundary, total time counted from check_out_time, CSV report)
    4. Auto Check-Out (early manual checkout allowed, management command + deterministic fallback, historical guard)
    5. Admin-approved Correction Request bypasses live shift window & computes overtime
    """

    def setUp(self):
        from organization.models import OrganizationSettings

        self.client = APIClient()
        self.org = Organization.objects.create(name="Schedule Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Operations")
        self.post = Post.objects.create(department=self.dept, title="Specialist")

        self.admin_user = Account.objects.create(
            email="sched.admin@test.com", first_name="Sched", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="sched.emp@test.com", first_name="Sched", last_name="Emp"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

        self.office_lat, self.office_lng = 27.7042, 85.3067
        self.home_lat, self.home_lng = 27.7215, 85.3206

        self.org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=self.office_lat,
            office_longitude=self.office_lng,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
            checkout_mode='manual',
            enforce_check_in_window=False,
            check_in_time=None,
            check_out_time=None,
            overtime_grace_minutes=10,
            require_overtime_approval=False,
        )

    def test_default_settings_use_auto_mode_0930_to_1700(self):
        """New OrganizationSettings default to Auto Mode with 09:30 AM - 05:00 PM shift."""
        from organization.models import OrganizationSettings
        other_org = Organization.objects.create(name="Default Auto Org")
        default_settings = OrganizationSettings.objects.create(organization=other_org)
        self.assertEqual(default_settings.checkout_mode, 'auto')
        self.assertEqual(default_settings.check_in_time, time(9, 30))
        self.assertEqual(default_settings.check_out_time, time(17, 0))
        self.assertFalse(default_settings.enforce_check_in_window)

    def test_settings_validation_and_org_time_sync(self):
        """Settings API validates required times, ordering, and syncs Organization.opening/closing_time."""
        self.client.force_authenticate(user=self.admin_user)

        # Enforce check-in window without times -> 400
        res_no_times = self.client.patch('/api/organization/settings/', {
            'enforce_check_in_window': True,
        })
        self.assertEqual(res_no_times.status_code, status.HTTP_400_BAD_REQUEST)

        # Auto check-out without check_out_time -> 400
        res_auto_no_time = self.client.patch('/api/organization/settings/', {
            'checkout_mode': 'auto',
        })
        self.assertEqual(res_auto_no_time.status_code, status.HTTP_400_BAD_REQUEST)

        # check_out_time <= check_in_time -> 400
        res_reversed = self.client.patch('/api/organization/settings/', {
            'check_in_time': '17:00:00',
            'check_out_time': '09:00:00',
        })
        self.assertEqual(res_reversed.status_code, status.HTTP_400_BAD_REQUEST)

        # Valid save syncs opening_time/closing_time & stamps auto_checkout_enabled_since when auto
        res_ok = self.client.patch('/api/organization/settings/', {
            'checkout_mode': 'auto',
            'enforce_check_in_window': True,
            'check_in_time': '09:00:00',
            'check_out_time': '17:00:00',
            'overtime_grace_minutes': 10,
        })
        self.assertEqual(res_ok.status_code, status.HTTP_200_OK)
        self.org.refresh_from_db()
        self.org_settings.refresh_from_db()
        self.assertEqual(self.org.opening_time, time(9, 0))
        self.assertEqual(self.org.closing_time, time(17, 0))
        self.assertIsNotNone(self.org_settings.auto_checkout_enabled_since)

    def test_check_in_window_enforced_for_in_office_and_wfh(self):
        """Check-In is blocked before check_in_time and after check_out_time for both In-Office & WFH."""
        import nepali_datetime
        from unittest.mock import patch

        self.org_settings.enforce_check_in_window = True
        self.org_settings.check_in_time = time(9, 0)
        self.org_settings.check_out_time = time(17, 0)
        self.org_settings.save()

        # Also grant active permanent WFH to test WFH enforcement
        RemoteWorkPermission.objects.update_or_create(
            employee=self.emp,
            defaults={
                'is_allowed': True,
                'remote_lat': self.home_lat,
                'remote_lng': self.home_lng,
            },
        )

        self.client.force_authenticate(user=self.emp_user)
        real_ndt = nepali_datetime.datetime

        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            # 08:45 AM (In-Office) -> 403
            mock_dt.now.return_value = real_ndt(2083, 8, 25, 8, 45, 0)
            res_early = self.client.post('/api/attendance/check-in/', {
                'latitude': self.office_lat,
                'longitude': self.office_lng,
            })
            self.assertEqual(res_early.status_code, status.HTTP_403_FORBIDDEN)
            self.assertIn('09:00 am', res_early.data['error'].lower())

            # 08:45 AM (Remote/WFH) -> 403 as well
            res_early_wfh = self.client.post('/api/attendance/check-in/', {
                'latitude': self.home_lat,
                'longitude': self.home_lng,
            })
            self.assertEqual(res_early_wfh.status_code, status.HTTP_403_FORBIDDEN)

            # 17:15 PM -> 403
            mock_dt.now.return_value = real_ndt(2083, 8, 25, 17, 15, 0)
            res_late = self.client.post('/api/attendance/check-in/', {
                'latitude': self.office_lat,
                'longitude': self.office_lng,
            })
            self.assertEqual(res_late.status_code, status.HTTP_403_FORBIDDEN)
            self.assertIn('05:00 pm', res_late.data['error'].lower())

            # 08:55 AM (5 min early grace before 09:00 AM -> 200 OK)
            mock_dt.now.return_value = real_ndt(2083, 8, 25, 8, 55, 0)
            res_ok = self.client.post('/api/attendance/check-in/', {
                'latitude': self.home_lat,
                'longitude': self.home_lng,
            })
            self.assertEqual(res_ok.status_code, status.HTTP_200_OK)
            self.assertTrue(res_ok.data['is_remote'])

    def test_manual_checkout_overtime_grace_and_csv_export(self):
        """Checkout <= check_out_time + 10m has 0 OT; > 10m counts total minutes past check_out_time."""
        import nepali_datetime
        from unittest.mock import patch

        self.org_settings.checkout_mode = 'manual'
        self.org_settings.enforce_check_in_window = True
        self.org_settings.check_in_time = time(9, 0)
        self.org_settings.check_out_time = time(17, 0)
        self.org_settings.overtime_grace_minutes = 10
        self.org_settings.save()

        self.client.force_authenticate(user=self.emp_user)
        real_ndt = nepali_datetime.datetime

        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            # Day 1: checkout at 17:09 -> within 10m grace -> no OT
            mock_dt.now.return_value = real_ndt(2083, 8, 20, 9, 15, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 8, 20, 17, 9, 0)
            co_grace = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co_grace.status_code, status.HTTP_200_OK)
            self.assertFalse(co_grace.data['is_overtime'])
            self.assertEqual(co_grace.data['overtime_minutes'], 0)

            # Day 2: checkout at exact 17:10:00 boundary -> still within grace -> no OT
            mock_dt.now.return_value = real_ndt(2083, 8, 21, 9, 5, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 8, 21, 17, 10, 0)
            co_boundary = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co_boundary.status_code, status.HTTP_200_OK)
            self.assertFalse(co_boundary.data['is_overtime'])
            self.assertEqual(co_boundary.data['overtime_minutes'], 0)

            # Day 3: checkout at 17:25:00 -> +25m OT (counted from 17:00)
            mock_dt.now.return_value = real_ndt(2083, 8, 22, 9, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 8, 22, 17, 25, 0)
            co_ot = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co_ot.status_code, status.HTTP_200_OK)
            self.assertTrue(co_ot.data['is_overtime'])
            self.assertEqual(co_ot.data['overtime_minutes'], 25)
            self.assertEqual(co_ot.data['overtime_label'], '+25m OT')

            # today-status reflects overtime
            status_res = self.client.get('/api/attendance/today-status/')
            self.assertTrue(status_res.data['is_overtime_today'])
            self.assertEqual(status_res.data['overtime_minutes_today'], 25)
            self.assertEqual(status_res.data['overtime_label_today'], '+25m OT')

            # list endpoint includes overtime badge fields
            list_res = self.client.get(f'/api/attendance/list/?employee={self.emp.id}')
            by_date = {r['date']: r for r in list_res.data['results']}
            self.assertTrue(by_date['2083-08-22']['is_overtime'])
            self.assertEqual(by_date['2083-08-22']['overtime_minutes'], 25)
            self.assertFalse(by_date['2083-08-21']['is_overtime'])

        # CSV export includes Total Overtime (Month)
        self.client.force_authenticate(user=self.admin_user)
        csv_res = self.client.get('/api/attendance/generate-report/?year=2083&month=8')
        self.assertEqual(csv_res.status_code, status.HTTP_200_OK)
        csv_text = csv_res.content.decode('utf-8')
        self.assertIn('Total Overtime (Month)', csv_text)
        self.assertIn('25m', csv_text)

    def test_foreground_geofenced_auto_checkout_overtime_and_no_blind_server_close(self):
        """Auto mode requires foreground GPS-verified checkout (no blind 5 PM server close) and records Overtime past grace."""
        import nepali_datetime
        from unittest.mock import patch
        from django.core.management import call_command

        enabled_day = nepali_date(2083, 8, 20)

        self.org_settings.checkout_mode = 'auto'
        self.org_settings.enforce_check_in_window = True
        self.org_settings.check_in_time = time(9, 0)
        self.org_settings.check_out_time = time(17, 0)
        self.org_settings.overtime_grace_minutes = 10
        self.org_settings.auto_checkout_enabled_since = enabled_day
        self.org_settings.save()

        self.client.force_authenticate(user=self.emp_user)
        real_ndt = nepali_datetime.datetime

        # 1. Early manual checkout on day 19 works cleanly without auto flag or OT
        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 8, 19, 9, 5, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 8, 19, 13, 0, 0)
            early_co = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(early_co.status_code, status.HTTP_200_OK)
            self.assertFalse(early_co.data['is_auto_checked_out'])
            self.assertEqual(early_co.data['overtime_minutes'], 0)

            # Day 20: On-time check-in at 09:00 and keep session open past 17:00
            mock_dt.now.return_value = real_ndt(2083, 8, 20, 9, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

        # 2. Management command does NOT blindly close open session at 17:05
        call_command('process_auto_checkout')
        day_att = Attendance.objects.get(employee=self.emp, date=enabled_day)
        last_cio = day_att.check_ins_outs.order_by('id').last()
        self.assertIsNone(last_cio.check_out)
        self.assertFalse(last_cio.is_auto_checked_out)

        # 3. At 17:15, today-status stays checked in AND shows live Overtime (+15m OT) even in Auto Mode
        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 8, 20, 17, 15, 0)
            st_res = self.client.get('/api/attendance/today-status/')
            self.assertEqual(st_res.status_code, status.HTTP_200_OK)
            self.assertTrue(st_res.data['is_checked_in'])
            self.assertEqual(st_res.data['overtime_minutes_today'], 15)
            self.assertTrue(st_res.data['is_overtime_today'])

            # 4. Foreground auto check-out from outside office geofence is rejected (403)
            far_co = self.client.post(
                '/api/attendance/check-out/',
                {'latitude': 27.6000, 'longitude': 85.2000, 'is_auto': True},
            )
            self.assertEqual(far_co.status_code, status.HTTP_403_FORBIDDEN)

            # 5. Foreground auto check-out inside office geofence at 17:25 succeeds with Auto flag & +25m OT
            mock_dt.now.return_value = real_ndt(2083, 8, 20, 17, 25, 0)
            auto_co = self.client.post(
                '/api/attendance/check-out/',
                {'latitude': self.office_lat, 'longitude': self.office_lng, 'is_auto': True},
            )
            self.assertEqual(auto_co.status_code, status.HTTP_200_OK)
            self.assertTrue(auto_co.data['is_auto_checked_out'])
            self.assertEqual(auto_co.data['overtime_minutes'], 25)
            self.assertTrue(auto_co.data['is_overtime'])

        last_cio.refresh_from_db()
        self.assertEqual(last_cio.check_out, time(17, 25))
        self.assertTrue(last_cio.is_auto_checked_out)
        self.assertEqual(last_cio.overtime_minutes, 25)

    def test_correction_request_bypasses_live_window_and_calculates_overtime(self):
        """Admin-approved correction request succeeds even outside live shift hours and computes OT."""
        self.org_settings.checkout_mode = 'manual'
        self.org_settings.enforce_check_in_window = True
        self.org_settings.check_in_time = time(9, 0)
        self.org_settings.check_out_time = time(17, 0)
        self.org_settings.overtime_grace_minutes = 10
        self.org_settings.save()

        self.client.force_authenticate(user=self.emp_user)
        req_res = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-08-15',
            'requested_check_in': '09:00:00',
            'requested_check_out': '17:30:00',
            'reason': 'Worked late on release deployment',
        })
        self.assertEqual(req_res.status_code, status.HTTP_201_CREATED)
        corr_id = req_res.data['id']

        self.client.force_authenticate(user=self.admin_user)
        approve_res = self.client.patch(f'/api/attendance/correction-requests/{corr_id}/action/', {
            'status': 'approved',
        })
        self.assertEqual(approve_res.status_code, status.HTTP_200_OK)

        att = Attendance.objects.get(employee=self.emp, date=nepali_date(2083, 8, 15))
        cio = att.check_ins_outs.first()
        self.assertEqual(cio.overtime_minutes, 30)


class WorkActivityLogTests(TestCase):
    """
    Tests for independent Break & Work Activity tracking:
    1. Guards (must be checked in, single active activity, note required for 'other', admin blocked)
    2. Break vs Productive Work Activity (Meeting does NOT reduce net_hours; total_hours untouched; High Break alert; CSV)
    3. Auto-close open break on manual CheckOut
    4. Auto-close open break on Auto Check-Out + Admin live presence ('On Lunch')
    """

    def setUp(self):
        from organization.models import OrganizationSettings

        self.client = APIClient()
        self.org = Organization.objects.create(name="Activity Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Delivery")
        self.post = Post.objects.create(department=self.dept, title="Engineer")

        self.admin_user = Account.objects.create(
            email="act.admin@test.com", first_name="Act", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="act.emp@test.com", first_name="Act", last_name="Staff"
        )
        self.emp = Employee.objects.create(user=self.emp_user, post=self.post)

        self.office_lat, self.office_lng = 27.7042, 85.3067
        self.org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=self.office_lat,
            office_longitude=self.office_lng,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
            checkout_mode='manual',
            enforce_check_in_window=False,
            check_in_time=time(9, 0),
            check_out_time=time(17, 0),
            max_daily_break_minutes=60,
            require_overtime_approval=False,
        )

    def test_activity_guards_not_checked_in_overlap_and_other_note(self):
        """Starting requires active check-in, blocks overlap, requires note for 'other', and blocks admins."""
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime

        # Admin cannot log break
        self.client.force_authenticate(user=self.admin_user)
        res_admin = self.client.post('/api/attendance/activities/start/', {'category': 'lunch'})
        self.assertEqual(res_admin.status_code, status.HTTP_403_FORBIDDEN)

        # Employee not checked in -> 400
        self.client.force_authenticate(user=self.emp_user)
        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 8, 25, 10, 0, 0)
            res_not_in = self.client.post('/api/attendance/activities/start/', {'category': 'lunch'})
            self.assertEqual(res_not_in.status_code, status.HTTP_400_BAD_REQUEST)

            # Check in first
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

            # 'other' without note -> 400
            res_other_empty = self.client.post('/api/attendance/activities/start/', {'category': 'other', 'note': ''})
            self.assertEqual(res_other_empty.status_code, status.HTTP_400_BAD_REQUEST)

            # Start lunch -> 201
            mock_dt.now.return_value = real_ndt(2083, 8, 25, 12, 0, 0)
            res_start = self.client.post('/api/attendance/activities/start/', {'category': 'lunch'})
            self.assertEqual(res_start.status_code, status.HTTP_201_CREATED)
            self.assertTrue(res_start.data['activity']['is_break'])

            # Overlap while lunch is active -> 409
            res_dup = self.client.post('/api/attendance/activities/start/', {'category': 'tea'})
            self.assertEqual(res_dup.status_code, status.HTTP_409_CONFLICT)

            # End lunch at 12:30 -> 30m logged
            mock_dt.now.return_value = real_ndt(2083, 8, 25, 12, 30, 0)
            res_end = self.client.post('/api/attendance/activities/end/')
            self.assertEqual(res_end.status_code, status.HTTP_200_OK)
            self.assertEqual(res_end.data['activity']['duration_minutes'], 30)

    def test_breaks_vs_productive_activity_net_hours_high_break_and_csv(self):
        """Breaks deduct from net_hours and flag High Break (>60m), while Meeting stays productive and total_hours is untouched."""
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime
        self.client.force_authenticate(user=self.emp_user)

        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            # Check in 09:00
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 9, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

            # Lunch break: 12:00 - 12:45 (45m break)
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 12, 0, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/start/', {'category': 'lunch'}).status_code, status.HTTP_201_CREATED)
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 12, 45, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/end/').status_code, status.HTTP_200_OK)

            # Productive meeting: 14:00 - 14:30 (30m work activity — NOT a break)
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 14, 0, 0)
            res_mtg = self.client.post('/api/attendance/activities/start/', {'category': 'meeting', 'note': 'Sprint sync'})
            self.assertEqual(res_mtg.status_code, status.HTTP_201_CREATED)
            self.assertFalse(res_mtg.data['activity']['is_break'])
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 14, 30, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/end/').status_code, status.HTTP_200_OK)

            # Tea break: 15:30 - 15:55 (25m break -> total breaks = 70m > 60m -> High Break!)
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 15, 30, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/start/', {'category': 'tea'}).status_code, status.HTTP_201_CREATED)
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 15, 55, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/end/').status_code, status.HTTP_200_OK)

            # Check out 17:00 -> total_hours = 8.0 (unchanged!), break = 70m, net_hours = 6.83
            mock_dt.now.return_value = real_ndt(2083, 8, 24, 17, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

            list_res = self.client.get(f'/api/attendance/list/?employee={self.emp.id}')
            self.assertEqual(list_res.status_code, status.HTTP_200_OK)
            row = list_res.data['results'][0]
            self.assertEqual(row['total_hours'], 8.0)
            self.assertEqual(row['break_minutes'], 70)
            self.assertEqual(row['work_activity_minutes'], 30)
            self.assertAlmostEqual(row['net_hours'], 6.83, places=2)
            self.assertTrue(row['is_high_break'])
            self.assertEqual(len(row['activities']), 3)

        # CSV includes Total Break Time & Net Active Hours
        self.client.force_authenticate(user=self.admin_user)
        csv_res = self.client.get('/api/attendance/generate-report/?year=2083&month=8')
        self.assertEqual(csv_res.status_code, status.HTTP_200_OK)
        csv_text = csv_res.content.decode('utf-8')
        self.assertIn('Total Break Time (Month)', csv_text)
        self.assertIn('Net Active Hours (Month)', csv_text)
        self.assertIn('1h 10m', csv_text)
        self.assertIn('6h 50m', csv_text)

    def test_auto_close_activity_on_manual_and_auto_checkout_and_admin_live_status(self):
        """Open break auto-closes on manual CheckOut and Auto Check-Out; Admin sees live status while active."""
        import nepali_datetime
        from unittest.mock import patch
        from attendance.models import WorkActivityLog

        real_ndt = nepali_datetime.datetime
        self.client.force_authenticate(user=self.emp_user)

        # 1. Manual CheckOut auto-closes open personal break
        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 8, 22, 9, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 8, 22, 16, 30, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/start/', {'category': 'personal'}).status_code, status.HTTP_201_CREATED)

            # Admin live presence sees active personal break
            self.client.force_authenticate(user=self.admin_user)
            pres_res = self.client.get('/api/attendance/today-attendance-status/')
            self.assertEqual(pres_res.status_code, status.HTTP_200_OK)
            emp_pres = next(r for r in pres_res.data if r['employee_id'] == self.emp.id)
            self.assertIsNotNone(emp_pres['active_activity'])
            self.assertEqual(emp_pres['active_activity']['category'], 'personal')

            # Employee checks out manually at 17:00 without ending break -> auto-closes at 17:00
            self.client.force_authenticate(user=self.emp_user)
            mock_dt.now.return_value = real_ndt(2083, 8, 22, 17, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

        act1 = WorkActivityLog.objects.get(employee=self.emp, date=nepali_date(2083, 8, 22))
        self.assertEqual(act1.end_time, time(17, 0))
        self.assertEqual(act1.duration_minutes, 30)
        self.assertTrue(act1.auto_closed)

        # 2. Foreground Auto Check-Out also auto-closes open break and records Overtime
        self.org_settings.checkout_mode = 'auto'
        self.org_settings.auto_checkout_enabled_since = nepali_date(2083, 8, 23)
        self.org_settings.save()

        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 8, 23, 9, 0, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 8, 23, 16, 40, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/start/', {'category': 'lunch'}).status_code, status.HTTP_201_CREATED)

            # Foreground Auto Check-Out at 17:15 inside geofence auto-closes lunch at 17:15 AND records +15m OT
            mock_dt.now.return_value = real_ndt(2083, 8, 23, 17, 15, 0)
            co_res = self.client.post(
                '/api/attendance/check-out/',
                {'latitude': self.office_lat, 'longitude': self.office_lng, 'is_auto': True},
            )
            self.assertEqual(co_res.status_code, status.HTTP_200_OK)
            self.assertTrue(co_res.data['is_auto_checked_out'])
            self.assertEqual(co_res.data['overtime_minutes'], 15)

            st_res = self.client.get('/api/attendance/today-status/')
            self.assertFalse(st_res.data['is_checked_in'])
            self.assertIsNone(st_res.data['active_activity'])
            self.assertEqual(st_res.data['today_break_minutes'], 35)

        act2 = WorkActivityLog.objects.get(employee=self.emp, date=nepali_date(2083, 8, 23))
        self.assertEqual(act2.end_time, time(17, 15))
        self.assertEqual(act2.duration_minutes, 35)
        self.assertTrue(act2.auto_closed)


class AttendanceDeduplicationAndUniquenessTests(TestCase):
    def setUp(self):
        self.org = Organization.objects.create(name='Dedup Org')
        self.dept = Department.objects.create(organization=self.org, department_name='Engineering')
        self.post = Post.objects.create(department=self.dept, title='Engineer')
        self.user = Account.objects.create(
            email='dedup@test.com', first_name='Dedup', last_name='User'
        )
        self.emp = Employee.objects.create(user=self.user, post=self.post)

    def test_unique_active_attendance_constraint_and_soft_delete(self):
        from django.db import IntegrityError, transaction

        day = nepali_date(2083, 8, 23)
        att1 = Attendance.objects.create(organization=self.org, employee=self.emp, date=day)

        with self.assertRaises(IntegrityError):
            with transaction.atomic():
                Attendance.objects.create(organization=self.org, employee=self.emp, date=day)

        # Soft-deleting the first row allows creating a new active row for the same day
        att1.delete()
        att2 = Attendance.objects.create(organization=self.org, employee=self.emp, date=day)
        self.assertIsNotNone(att2.pk)

    def test_dedup_removes_phantom_open_checkinout_preserves_multi_session(self):
        from importlib import import_module
        from django.apps import apps

        mig = import_module(
            'attendance.migrations.0017_deduplicate_attendance_and_unique_constraint'
        )
        day24 = nepali_date(2083, 8, 24)
        att = Attendance.objects.create(organization=self.org, employee=self.emp, date=day24)

        # Phantom open CheckInOut created within 1s of the closed session (24 Mangsir bug)
        closed_morning = CheckInOut.objects.create(
            attendance=att,
            check_in=time(9, 15, 47),
            check_out=time(17, 0, 0),
            is_auto_checked_out=True,
        )
        phantom_open = CheckInOut.objects.create(
            attendance=att,
            check_in=time(9, 15, 47),
            check_out=None,
        )
        # Distinct afternoon overtime/second session (>10s apart) must be preserved
        second_session = CheckInOut.objects.create(
            attendance=att,
            check_in=time(18, 0, 0),
            check_out=time(20, 0, 0),
        )

        mig.deduplicate_attendance_and_checkins(apps, None)

        remaining_ids = list(
            CheckInOut.objects.filter(attendance=att).order_by('id').values_list('id', flat=True)
        )
        self.assertEqual(remaining_ids, [closed_morning.id, second_session.id])
        self.assertFalse(CheckInOut.objects.filter(pk=phantom_open.pk).exists())


class MyMonthlyAttendanceReportTests(TestCase):
    def setUp(self):
        self.org = Organization.objects.create(name="Report Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Eng")
        self.post = Post.objects.create(department=self.dept, title="Dev")

        self.user_a = Account.objects.create(
            email="emp.a@test.com", first_name="Emp", last_name="Alpha"
        )
        self.user_a.set_password("pass1234")
        self.user_a.save()
        self.emp_a = Employee.objects.create(
            user=self.user_a,
            post=self.post,
            phone_no="9800000101",
            official_email="emp.a@test.com",
            personal_email="emp.a.p@test.com",
            father_name="Father A",
        )

        self.user_b = Account.objects.create(
            email="emp.b@test.com", first_name="Emp", last_name="Beta"
        )
        self.user_b.set_password("pass1234")
        self.user_b.save()
        self.emp_b = Employee.objects.create(
            user=self.user_b,
            post=self.post,
            phone_no="9800000102",
            official_email="emp.b@test.com",
            personal_email="emp.b.p@test.com",
            father_name="Father B",
        )
        self.client = APIClient()

    def test_unauthenticated_cannot_download(self):
        res = self.client.get('/api/attendance/my-monthly-report/?year=2083&month=9')
        self.assertEqual(res.status_code, status.HTTP_401_UNAUTHORIZED)

    def test_employee_downloads_only_own_monthly_csv(self):
        from attendance.models import WorkActivityLog

        d1 = nepali_date(2083, 9, 10)
        d2 = nepali_date(2083, 9, 11)
        att_a = Attendance.objects.create(
            organization=self.org, employee=self.emp_a, date=d1, is_remote=True
        )
        CheckInOut.objects.create(
            attendance=att_a,
            check_in=time(9, 30, 0),
            check_out=time(17, 30, 0),
            overtime_minutes=30,
        )
        WorkActivityLog.objects.create(
            organization=self.org,
            employee=self.emp_a,
            date=d1,
            category='lunch',
            is_break=True,
            start_time=time(13, 0, 0),
            end_time=time(13, 30, 0),
            duration_minutes=30,
        )

        # Other employee's record in same month — must NEVER leak into emp_a's CSV
        att_b = Attendance.objects.create(
            organization=self.org, employee=self.emp_b, date=d2, is_remote=False
        )
        CheckInOut.objects.create(
            attendance=att_b,
            check_in=time(9, 0, 0),
            check_out=time(18, 0, 0),
        )

        self.client.force_authenticate(user=self.user_a)
        res = self.client.get(
            f'/api/attendance/my-monthly-report/?year=2083&month=9&employee={self.emp_b.id}'
        )
        self.assertEqual(res.status_code, status.HTTP_200_OK)
        self.assertIn('text/csv', res['Content-Type'])
        self.assertIn('my_attendance_', res['Content-Disposition'])

        body = res.content.decode('utf-8')
        self.assertIn('2083-09-10', body)
        self.assertIn('Remote (WFH)', body)
        self.assertIn('8.00h', body)
        self.assertIn('30m', body)
        self.assertIn('7.50h', body)
        self.assertIn('+30m', body)
        self.assertIn('emp.a@test.com', body)
        # Ensure Emp Beta's attendance date & email are completely excluded
        self.assertNotIn('2083-09-11', body)
        self.assertNotIn('emp.b@test.com', body)

    def test_invalid_month_returns_400(self):
        self.client.force_authenticate(user=self.user_a)
        res = self.client.get('/api/attendance/my-monthly-report/?year=2083&month=15')
        self.assertEqual(res.status_code, status.HTTP_400_BAD_REQUEST)


class GlobalOvertimePolicyAndCsvAuditTests(TestCase):
    """
    Comprehensive tests for Global Overtime Policy modes, check-in grace,
    break deduction, midnight crossover, CSV cross-day Net Hours fix,
    Work Activity CSV column, and Monthly Target shift alignment.
    """

    def setUp(self):
        from organization.models import OrganizationSettings

        self.client = APIClient()
        self.org = Organization.objects.create(
            name="OT Policy Org",
            opening_time=time(9, 0),
            closing_time=time(17, 0),
        )
        self.dept = Department.objects.create(organization=self.org, department_name="Engineering")
        self.post = Post.objects.create(department=self.dept, title="Developer")

        self.admin_user = Account.objects.create(
            email="ot.admin@test.com", first_name="OT", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="ot.emp@test.com", first_name="OT", last_name="Staff"
        )
        self.emp = Employee.objects.create(
            user=self.emp_user,
            post=self.post,
            phone_no="9800000201",
            official_email="ot.emp@test.com",
            personal_email="ot.emp.p@test.com",
            father_name="Father OT",
        )

        self.office_lat, self.office_lng = 27.7042, 85.3067
        self.org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=self.office_lat,
            office_longitude=self.office_lng,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
            checkout_mode='manual',
            enforce_check_in_window=False,
            check_in_time=time(9, 30),
            check_out_time=time(17, 0),
            overtime_enabled=True,
            overtime_policy_mode='strict_checkin_and_shift',
            overtime_checkin_grace_minutes=15,
            overtime_grace_minutes=10,
            deduct_breaks_from_overtime=False,
            require_overtime_approval=False,
        )

    def test_strict_checkin_and_shift_unit_scenarios(self):
        from attendance.schedule_utils import compute_overtime_minutes

        # 1. On-time 09:30 -> 17:25 (7h 55m worked on 7h 30m shift) -> +25m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 25), time(17, 0), 10,
                first_check_in=time(9, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600 + 55 * 60,
                org_settings=self.org_settings,
            ),
            25,
        )
        # 2. Late beyond 15m check-in grace (09:46 -> 18:30, 8h 44m worked) -> 0m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(18, 30), time(17, 0), 10,
                first_check_in=time(9, 46),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=8 * 3600 + 44 * 60,
                org_settings=self.org_settings,
            ),
            0,
        )
        # 3. Within 15m check-in grace (09:40 -> 17:30, 7h 50m worked = +20m > 10m grace) -> +20m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 30), time(17, 0), 10,
                first_check_in=time(9, 40),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600 + 50 * 60,
                org_settings=self.org_settings,
            ),
            20,
        )
        # 4. Within check-in grace (09:40 -> 17:20, 7h 40m worked = +10m <= 10m grace) -> 0m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 20), time(17, 0), 10,
                first_check_in=time(9, 40),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600 + 40 * 60,
                org_settings=self.org_settings,
            ),
            0,
        )
        # 5. Early check-in (08:30 -> 17:05): worked 8h 35m, but only 5m past 17:00 -> 0m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 5), time(17, 0), 10,
                first_check_in=time(8, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=8 * 3600 + 35 * 60,
                org_settings=self.org_settings,
            ),
            0,
        )
        # 6. Early check-in (08:30 -> 17:20): capped at 20m past 17:00, NOT 80m
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 20), time(17, 0), 10,
                first_check_in=time(8, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=8 * 3600 + 50 * 60,
                org_settings=self.org_settings,
            ),
            20,
        )
        # 7. Split-session gap (09:30-13:00 + 14:00-17:30 = 7h 00m < 7h 30m shift) -> 0m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 30), time(17, 0), 10,
                first_check_in=time(9, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600,
                org_settings=self.org_settings,
            ),
            0,
        )
        # 8. Midnight crossover (09:30 -> 00:30 next day = 15h worked, 7h 30m past 17:00) -> 450m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(0, 30), time(17, 0), 10,
                first_check_in=time(9, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=15 * 3600,
                org_settings=self.org_settings,
            ),
            450,
        )

    def test_full_shift_duration_and_legacy_and_disabled_modes(self):
        from attendance.schedule_utils import compute_overtime_minutes

        # Mode B: full_shift_duration (late arrival allowed, must make up late time first)
        self.org_settings.overtime_policy_mode = 'full_shift_duration'
        self.org_settings.save()
        # 10:30 -> 17:30 (7h 00m < 7h 30m) -> 0m
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 30), time(17, 0), 10,
                first_check_in=time(10, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600,
                org_settings=self.org_settings,
            ),
            0,
        )
        # 10:30 -> 18:20 (7h 50m = +20m over 7h 30m shift) -> +20m
        self.assertEqual(
            compute_overtime_minutes(
                time(18, 20), time(17, 0), 10,
                first_check_in=time(10, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600 + 50 * 60,
                org_settings=self.org_settings,
            ),
            20,
        )

        # Mode C: after_checkout_only (legacy)
        self.org_settings.overtime_policy_mode = 'after_checkout_only'
        self.org_settings.save()
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 25), time(17, 0), 10,
                first_check_in=time(11, 0),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=6 * 3600 + 25 * 60,
                org_settings=self.org_settings,
            ),
            25,
        )

        # Master switch OFF: always 0m
        self.org_settings.overtime_enabled = False
        self.org_settings.save()
        self.assertEqual(
            compute_overtime_minutes(
                time(19, 0), time(17, 0), 10,
                first_check_in=time(9, 30),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=9 * 3600 + 30 * 60,
                org_settings=self.org_settings,
            ),
            0,
        )

    def test_deduct_breaks_from_overtime_and_checkout_api(self):
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime
        self.org_settings.deduct_breaks_from_overtime = True
        self.org_settings.save()
        self.client.force_authenticate(user=self.emp_user)

        with patch('attendance.api.views.nepali_datetime.datetime') as mock_dt:
            # Check in on time 09:30
            mock_dt.now.return_value = real_ndt(2083, 9, 5, 9, 30, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            # 45m lunch break (is_break=True) -> MUST deduct from OT
            mock_dt.now.return_value = real_ndt(2083, 9, 5, 13, 0, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/start/', {'category': 'lunch'}).status_code, status.HTTP_201_CREATED)
            mock_dt.now.return_value = real_ndt(2083, 9, 5, 13, 45, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/end/').status_code, status.HTTP_200_OK)

            # 30m client meeting (is_break=False) -> must NOT deduct from OT
            mock_dt.now.return_value = real_ndt(2083, 9, 5, 15, 0, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/start/', {'category': 'meeting', 'note': 'Client'}).status_code, status.HTTP_201_CREATED)
            mock_dt.now.return_value = real_ndt(2083, 9, 5, 15, 30, 0)
            self.assertEqual(self.client.post('/api/attendance/activities/end/').status_code, status.HTTP_200_OK)

            # Check out 18:00 -> +60m gross minus 45m break = +15m OT (> 10m grace)
            mock_dt.now.return_value = real_ndt(2083, 9, 5, 18, 0, 0)
            co = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co.status_code, status.HTTP_200_OK)
            self.assertEqual(co.data['overtime_minutes'], 15)

    def test_correction_request_enforces_strict_overtime_policy(self):
        # Late check-in 10:00 -> 18:00 under strict_checkin_and_shift must record 0m OT
        self.client.force_authenticate(user=self.emp_user)
        r1 = self.client.post('/api/attendance/correction-requests/', {
            'requested_date': '2083-09-06',
            'requested_check_in': '10:00:00',
            'requested_check_out': '18:00:00',
            'reason': 'Arrived late and stayed late',
        })
        self.assertEqual(r1.status_code, status.HTTP_201_CREATED)

        self.client.force_authenticate(user=self.admin_user)
        a1 = self.client.patch(f"/api/attendance/correction-requests/{r1.data['id']}/action/", {'status': 'approved'})
        self.assertEqual(a1.status_code, status.HTTP_200_OK)

        att = Attendance.objects.get(employee=self.emp, date=nepali_date(2083, 9, 6))
        self.assertEqual(att.check_ins_outs.first().overtime_minutes, 0)

    def test_csv_cross_day_net_hours_fix_and_work_activity_column(self):
        from attendance.models import WorkActivityLog

        # Day 1: 09:30 -> 17:00 (7h 30m), 0m break, 45m meeting
        d1 = nepali_date(2083, 9, 10)
        att1 = Attendance.objects.create(organization=self.org, employee=self.emp, date=d1)
        CheckInOut.objects.create(attendance=att1, check_in=time(9, 30), check_out=time(17, 0))
        WorkActivityLog.objects.create(
            organization=self.org, employee=self.emp, date=d1,
            category='meeting', is_break=False,
            start_time=time(11, 0), end_time=time(11, 45), duration_minutes=45,
        )

        # Day 2: Missed check-out (0h worked) + 30m lunch break -> must NOT subtract from Day 1's Net Hours!
        d2 = nepali_date(2083, 9, 11)
        att2 = Attendance.objects.create(organization=self.org, employee=self.emp, date=d2)
        CheckInOut.objects.create(attendance=att2, check_in=time(9, 30), check_out=None)
        WorkActivityLog.objects.create(
            organization=self.org, employee=self.emp, date=d2,
            category='lunch', is_break=True,
            start_time=time(13, 0), end_time=time(13, 30), duration_minutes=30,
        )

        # 1. Employee personal CSV
        self.client.force_authenticate(user=self.emp_user)
        my_res = self.client.get('/api/attendance/my-monthly-report/?year=2083&month=9')
        self.assertEqual(my_res.status_code, status.HTTP_200_OK)
        my_csv = my_res.content.decode('utf-8')
        self.assertIn('Work Activity', my_csv)
        self.assertIn('Total Work Activity,45m', my_csv)
        # Net Active Hours must remain 7.50h (7h 30m), NOT 7.00h!
        self.assertIn('Total Net Active Hours,7h 30m', my_csv)
        self.assertIn(',7.50h,0m,Present', my_csv)

        # 2. Admin org-wide CSV
        self.client.force_authenticate(user=self.admin_user)
        adm_res = self.client.get('/api/attendance/generate-report/?year=2083&month=9')
        self.assertEqual(adm_res.status_code, status.HTTP_200_OK)
        adm_csv = adm_res.content.decode('utf-8')
        self.assertIn('Total Work Activity (Month)', adm_csv)
        self.assertIn('45m', adm_csv)
        # Net Active Hours (Month) must be 7h 30m, NOT 7h 0m!
        self.assertIn('7h 30m', adm_csv)
        self.assertNotIn('7h 0m', adm_csv)

    def test_monthly_target_hours_aligned_to_org_settings_shift(self):
        # Org opening/closing is 09:00-17:00 (8h), but OrganizationSettings shift is 09:30-17:00 (7.5h)
        self.client.force_authenticate(user=self.emp_user)
        res = self.client.get(f'/api/attendance/total-working-hour/{self.emp.id}/?year=2083&month=9')
        self.assertEqual(res.status_code, status.HTTP_200_OK)
        remaining = float(res.data['remaining_working_hour'])
        # 2083-09 has 26 non-Saturday working days -> 26 * 7.5 = 195.0h (NOT 26 * 8.0 = 208.0h)
        self.assertEqual(round(remaining * 2) % 15, 0)
        self.assertLess(remaining, 200.0)

    def test_admin_can_update_and_validate_global_overtime_settings(self):
        self.client.force_authenticate(user=self.admin_user)
        ok_res = self.client.patch('/api/organization/settings/', {
            'overtime_enabled': False,
            'overtime_policy_mode': 'full_shift_duration',
            'overtime_checkin_grace_minutes': 20,
            'deduct_breaks_from_overtime': True,
        }, format='json')
        self.assertEqual(ok_res.status_code, status.HTTP_200_OK)
        self.assertFalse(ok_res.data['overtime_enabled'])
        self.assertEqual(ok_res.data['overtime_policy_mode'], 'full_shift_duration')
        self.assertEqual(ok_res.data['overtime_checkin_grace_minutes'], 20)
        self.assertTrue(ok_res.data['deduct_breaks_from_overtime'])

        bad_res = self.client.patch('/api/organization/settings/', {
            'overtime_checkin_grace_minutes': 250,
        }, format='json')
        self.assertEqual(bad_res.status_code, status.HTTP_400_BAD_REQUEST)


class OvertimeApprovalRequestTests(TestCase):
    """
    Tests for the Admin-Approved Overtime Request workflow:
    - Default require_overtime_approval=True hides unapproved OT (0m everywhere)
    - Post-shift claim + partial Admin approval credits exact approved minutes across UI & CSV
    - Pre-approval settles min(approved_minutes, actual_policy_eligible_OT) upon check-out
    - Duplicate active guard, rejection & re-submission, 7-day past limit, role permissions
    """

    def setUp(self):
        from organization.models import OrganizationSettings

        self.client = APIClient()
        self.org = Organization.objects.create(name="OT Approval Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Tech")
        self.post = Post.objects.create(department=self.dept, title="Engineer")

        self.admin_user = Account.objects.create(
            email="ot.req.admin@test.com", first_name="OT", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="ot.req.emp@test.com", first_name="OT", last_name="Employee"
        )
        self.emp = Employee.objects.create(
            user=self.emp_user,
            post=self.post,
            phone_no="9800000301",
            official_email="ot.req.emp@test.com",
            personal_email="ot.req.emp.p@test.com",
            father_name="Father OT",
        )

        self.office_lat, self.office_lng = 27.7042, 85.3067
        self.org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=self.office_lat,
            office_longitude=self.office_lng,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
            checkout_mode='manual',
            enforce_check_in_window=False,
            check_in_time=time(9, 30),
            check_out_time=time(17, 0),
            overtime_enabled=True,
            overtime_policy_mode='strict_checkin_and_shift',
            overtime_checkin_grace_minutes=15,
            overtime_grace_minutes=10,
            deduct_breaks_from_overtime=False,
            require_overtime_approval=True,
        )

    def test_unapproved_ot_hidden_then_visible_after_post_shift_partial_approval(self):
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime
        today_bs = real_ndt(2083, 9, 15, 18, 0, 0).date()

        self.client.force_authenticate(user=self.emp_user)
        with patch('nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 9, 15, 9, 30, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

            # Check out at 18:00 (60m policy-eligible) WITHOUT an approved OvertimeRequest -> 0m recorded!
            mock_dt.now.return_value = real_ndt(2083, 9, 15, 18, 0, 0)
            co = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co.status_code, status.HTTP_200_OK)
            self.assertEqual(co.data['overtime_minutes'], 0)
            self.assertFalse(co.data['is_overtime'])
            self.assertEqual(co.data['eligible_overtime_minutes'], 60)
            self.assertTrue(co.data['can_request_overtime'])

            # today-status hides official OT (0m) but surfaces eligible_overtime_minutes_today=60 for request modal
            st = self.client.get('/api/attendance/today-status/')
            self.assertEqual(st.data['overtime_minutes_today'], 0)
            self.assertTrue(st.data['require_overtime_approval'])
            self.assertEqual(st.data['eligible_overtime_minutes_today'], 60)

            # CSV shows 0m OT before approval
            csv_before = self.client.get('/api/attendance/my-monthly-report/?year=2083&month=9').content.decode('utf-8')
            self.assertIn('Total Overtime,0m', csv_before)

            # Employee submits post-shift Overtime Request for 60m
            req_res = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': str(today_bs),
                'requested_minutes': 60,
                'reason': 'Production release deployment',
            }, format='json')
            self.assertEqual(req_res.status_code, status.HTTP_201_CREATED)
            self.assertEqual(req_res.data['actual_eligible_minutes'], 60)
            self.assertEqual(req_res.data['clock_summary']['policy_eligible_minutes'], 60)
            req_id = req_res.data['id']

            # Duplicate active request for same date is rejected (409)
            dup = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': str(today_bs),
                'requested_minutes': 30,
                'reason': 'Duplicate claim',
            }, format='json')
            self.assertEqual(dup.status_code, status.HTTP_409_CONFLICT)

            # Employee cannot self-approve (403)
            self_app = self.client.patch(f'/api/attendance/overtime-requests/{req_id}/action/', {
                'status': 'approved',
            }, format='json')
            self.assertEqual(self_app.status_code, status.HTTP_403_FORBIDDEN)

            # Admin approves with partial 45m + admin note
            self.client.force_authenticate(user=self.admin_user)
            adm_list = self.client.get('/api/attendance/overtime-requests/?status=pending')
            self.assertEqual(adm_list.status_code, status.HTTP_200_OK)
            self.assertEqual(len(adm_list.data), 1)
            self.assertEqual(adm_list.data[0]['clock_summary']['policy_eligible_minutes'], 60)

            app_res = self.client.patch(f'/api/attendance/overtime-requests/{req_id}/action/', {
                'status': 'approved',
                'approved_minutes': 45,
                'admin_note': 'Approved 45m for deployment',
            }, format='json')
            self.assertEqual(app_res.status_code, status.HTTP_200_OK)
            self.assertEqual(app_res.data['status'], 'approved')
            self.assertEqual(app_res.data['approved_minutes'], 45)

            # Immediately visible on Attendance List, Today Status, and BOTH CSVs!
            self.client.force_authenticate(user=self.emp_user)
            st_after = self.client.get('/api/attendance/today-status/')
            self.assertEqual(st_after.data['overtime_minutes_today'], 45)
            self.assertTrue(st_after.data['is_overtime_today'])

            list_after = self.client.get(f'/api/attendance/list/?employee={self.emp.id}')
            self.assertEqual(list_after.data['results'][0]['overtime_minutes'], 45)

            my_csv = self.client.get('/api/attendance/my-monthly-report/?year=2083&month=9').content.decode('utf-8')
            self.assertIn('Total Overtime,+45m', my_csv)

            self.client.force_authenticate(user=self.admin_user)
            adm_csv = self.client.get('/api/attendance/generate-report/?year=2083&month=9').content.decode('utf-8')
            self.assertIn('45m', adm_csv)

    def test_pre_approval_caps_final_ot_to_min_of_approved_and_actual(self):
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime

        with patch('nepali_datetime.datetime') as mock_dt:
            # Day 1: Pre-approved 60m at 14:00, employee checks out at 17:30 (only 30m actual) -> gets 30m!
            mock_dt.now.return_value = real_ndt(2083, 9, 16, 9, 30, 0)
            self.client.force_authenticate(user=self.emp_user)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )

            mock_dt.now.return_value = real_ndt(2083, 9, 16, 14, 0, 0)
            pre1 = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': '2083-09-16',
                'requested_minutes': 60,
                'reason': 'Pre-approved evening task',
            }, format='json')
            self.assertEqual(pre1.status_code, status.HTTP_201_CREATED)

            self.client.force_authenticate(user=self.admin_user)
            self.assertEqual(
                self.client.patch(f"/api/attendance/overtime-requests/{pre1.data['id']}/action/", {
                    'status': 'approved',
                    'approved_minutes': 60,
                }, format='json').status_code,
                status.HTTP_200_OK,
            )

            self.client.force_authenticate(user=self.emp_user)
            mock_dt.now.return_value = real_ndt(2083, 9, 16, 17, 30, 0)
            co1 = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co1.status_code, status.HTTP_200_OK)
            self.assertEqual(co1.data['overtime_minutes'], 30)

            # Day 2: Pre-approved 30m, employee works until 18:30 (90m actual) -> capped at 30m!
            mock_dt.now.return_value = real_ndt(2083, 9, 17, 9, 30, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            pre2 = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': '2083-09-17',
                'requested_minutes': 30,
                'reason': 'Short pre-approved release check',
            }, format='json')
            self.assertEqual(pre2.status_code, status.HTTP_201_CREATED)

            self.client.force_authenticate(user=self.admin_user)
            self.assertEqual(
                self.client.patch(f"/api/attendance/overtime-requests/{pre2.data['id']}/action/", {
                    'status': 'approved',
                    'approved_minutes': 30,
                }, format='json').status_code,
                status.HTTP_200_OK,
            )

            # While still clocked in at 17:45 (45m live), today-status caps live OT to 30m
            self.client.force_authenticate(user=self.emp_user)
            mock_dt.now.return_value = real_ndt(2083, 9, 17, 17, 45, 0)
            st_live = self.client.get('/api/attendance/today-status/')
            self.assertEqual(st_live.data['overtime_minutes_today'], 30)

            # Check out at 18:30 (90m actual) -> capped at 30m
            mock_dt.now.return_value = real_ndt(2083, 9, 17, 18, 30, 0)
            co2 = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co2.status_code, status.HTTP_200_OK)
            self.assertEqual(co2.data['overtime_minutes'], 30)

    def test_rejection_allows_resubmission_and_7_day_window_enforced(self):
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime
        with patch('nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 9, 20, 12, 0, 0)

            # Admin cannot submit employee OT request (403)
            self.client.force_authenticate(user=self.admin_user)
            adm_post = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': '2083-09-20',
                'requested_minutes': 60,
                'reason': 'Admin test',
            }, format='json')
            self.assertEqual(adm_post.status_code, status.HTTP_403_FORBIDDEN)

            # Employee > 7 days back -> 400
            self.client.force_authenticate(user=self.emp_user)
            old_req = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': '2083-09-10',
                'requested_minutes': 60,
                'reason': 'Too old',
            }, format='json')
            self.assertEqual(old_req.status_code, status.HTTP_400_BAD_REQUEST)

            # Future date (pre-approval) -> 201
            fut_req = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': '2083-09-22',
                'requested_minutes': 90,
                'reason': 'Scheduled weekend server migration',
            }, format='json')
            self.assertEqual(fut_req.status_code, status.HTTP_201_CREATED)

            # Admin rejects -> employee can re-submit for same date
            self.client.force_authenticate(user=self.admin_user)
            rej = self.client.patch(f"/api/attendance/overtime-requests/{fut_req.data['id']}/action/", {
                'status': 'rejected',
                'admin_note': 'Please specify ticket number',
            }, format='json')
            self.assertEqual(rej.status_code, status.HTTP_200_OK)
            self.assertEqual(rej.data['status'], 'rejected')

            self.client.force_authenticate(user=self.emp_user)
            resub = self.client.post('/api/attendance/overtime-requests/', {
                'requested_date': '2083-09-22',
                'requested_minutes': 60,
                'reason': 'Server migration for ticket #412',
            }, format='json')
            self.assertEqual(resub.status_code, status.HTTP_201_CREATED)


class LateArrivalRequestTests(TestCase):
    """
    Tests for the Late Arrival Request workflow:
    - Advance notice (today/future) & recent excuse (up to 3 days back)
    - Admin approval sets is_late_approved on Attendance List & CSVs
    - Extends strict Overtime check-in grace up to approved expected_arrival_time
      (employee still must arrive by approved time & complete full shift hours)
    - Duplicate active guard (409), rejection & re-submission, role permissions (403)
    """

    def setUp(self):
        from organization.models import OrganizationSettings

        self.client = APIClient()
        self.org = Organization.objects.create(name="Late Arrival Org")
        self.dept = Department.objects.create(organization=self.org, department_name="Delivery")
        self.post = Post.objects.create(department=self.dept, title="Developer")

        self.admin_user = Account.objects.create(
            email="late.admin@test.com", first_name="Late", last_name="Admin", is_superuser=True
        )
        self.org.admin_users.add(self.admin_user)

        self.emp_user = Account.objects.create(
            email="late.emp@test.com", first_name="Late", last_name="Staff"
        )
        self.emp = Employee.objects.create(
            user=self.emp_user,
            post=self.post,
            phone_no="9800000401",
            official_email="late.emp@test.com",
            personal_email="late.emp.p@test.com",
            father_name="Father Late",
        )

        self.office_lat, self.office_lng = 27.7042, 85.3067
        self.org_settings = OrganizationSettings.objects.create(
            organization=self.org,
            office_latitude=self.office_lat,
            office_longitude=self.office_lng,
            allowed_attendance_radius=100,
            enable_in_office_attendance=True,
            enable_remote_attendance=True,
            checkout_mode='manual',
            enforce_check_in_window=False,
            check_in_time=time(9, 30),
            check_out_time=time(17, 0),
            overtime_enabled=True,
            overtime_policy_mode='strict_checkin_and_shift',
            overtime_checkin_grace_minutes=10,
            overtime_grace_minutes=10,
            deduct_breaks_from_overtime=False,
            require_overtime_approval=False,
        )

    def test_approved_late_arrival_extends_ot_grace_and_marks_logs_and_csv(self):
        import nepali_datetime
        from unittest.mock import patch
        from attendance.schedule_utils import compute_overtime_minutes

        # Unit check: without approved late arrival, 10:25 -> 18:30 (8h 05m) gets 0m OT
        self.assertEqual(
            compute_overtime_minutes(
                time(18, 30), time(17, 0), 10,
                first_check_in=time(10, 25),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=8 * 3600 + 5 * 60,
                org_settings=self.org_settings,
            ),
            0,
        )
        # With approved late arrival 10:30: 10:25 -> 18:30 (8h 05m = +35m over 7h 30m shift) -> +35m OT!
        self.assertEqual(
            compute_overtime_minutes(
                time(18, 30), time(17, 0), 10,
                first_check_in=time(10, 25),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=8 * 3600 + 5 * 60,
                org_settings=self.org_settings,
                approved_late_arrival_time=time(10, 30),
            ),
            35,
        )
        # Arrived AFTER approved 10:30 (10:35) -> still 0m OT!
        self.assertEqual(
            compute_overtime_minutes(
                time(18, 30), time(17, 0), 10,
                first_check_in=time(10, 35),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600 + 55 * 60,
                org_settings=self.org_settings,
                approved_late_arrival_time=time(10, 30),
            ),
            0,
        )
        # Arrived by 10:25 but left at 17:30 (7h 05m < 7h 30m shift) -> still 0m OT!
        self.assertEqual(
            compute_overtime_minutes(
                time(17, 30), time(17, 0), 10,
                first_check_in=time(10, 25),
                scheduled_check_in=time(9, 30),
                total_worked_seconds=7 * 3600 + 5 * 60,
                org_settings=self.org_settings,
                approved_late_arrival_time=time(10, 30),
            ),
            0,
        )

        # Full API flow: employee requests 10:30 arrival -> admin approves -> check-in 10:25 -> check-out 18:30 -> +35m OT & CSV badges
        real_ndt = nepali_datetime.datetime
        with patch('nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 9, 18, 8, 45, 0)
            self.client.force_authenticate(user=self.emp_user)
            req = self.client.post('/api/attendance/late-arrival-requests/', {
                'requested_date': '2083-09-18',
                'expected_arrival_time': '10:30:00',
                'reason': 'Morning hospital visit',
            }, format='json')
            self.assertEqual(req.status_code, status.HTTP_201_CREATED)
            self.assertFalse(req.data['arrival_summary']['has_checked_in'])

            # Admin approves
            self.client.force_authenticate(user=self.admin_user)
            app = self.client.patch(f"/api/attendance/late-arrival-requests/{req.data['id']}/action/", {
                'status': 'approved',
                'admin_note': 'Approved, take care',
            }, format='json')
            self.assertEqual(app.status_code, status.HTTP_200_OK)
            self.assertEqual(app.data['status'], 'approved')

            # Employee checks in at 10:25 and checks out at 18:30 -> +35m OT
            self.client.force_authenticate(user=self.emp_user)
            mock_dt.now.return_value = real_ndt(2083, 9, 18, 10, 25, 0)
            self.assertEqual(
                self.client.post('/api/attendance/check-in/', {'latitude': self.office_lat, 'longitude': self.office_lng}).status_code,
                status.HTTP_200_OK,
            )
            mock_dt.now.return_value = real_ndt(2083, 9, 18, 18, 30, 0)
            co = self.client.post('/api/attendance/check-out/', {'latitude': self.office_lat, 'longitude': self.office_lng})
            self.assertEqual(co.status_code, status.HTTP_200_OK)
            self.assertEqual(co.data['overtime_minutes'], 35)

            # Attendance List shows is_late_approved=True
            list_res = self.client.get(f'/api/attendance/list/?employee={self.emp.id}')
            row = list_res.data['results'][0]
            self.assertTrue(row['is_late_approved'])
            self.assertEqual(row['approved_late_arrival_time'], '10:30:00')

            # Employee CSV includes (Late Approved)
            my_csv = self.client.get('/api/attendance/my-monthly-report/?year=2083&month=9').content.decode('utf-8')
            self.assertIn('Present (Late Approved)', my_csv)

            # Admin CSV includes Approved Late Arrivals column with 1
            self.client.force_authenticate(user=self.admin_user)
            adm_csv = self.client.get('/api/attendance/generate-report/?year=2083&month=9').content.decode('utf-8')
            self.assertIn('Approved Late Arrivals', adm_csv)
            self.assertIn(',35m,1\r\n', adm_csv)

    def test_late_arrival_window_duplicates_rejection_and_permissions(self):
        import nepali_datetime
        from unittest.mock import patch

        real_ndt = nepali_datetime.datetime
        with patch('nepali_datetime.datetime') as mock_dt:
            mock_dt.now.return_value = real_ndt(2083, 9, 20, 9, 0, 0)

            # Admin cannot submit employee late arrival request (403)
            self.client.force_authenticate(user=self.admin_user)
            self.assertEqual(
                self.client.post('/api/attendance/late-arrival-requests/', {
                    'requested_date': '2083-09-20',
                    'expected_arrival_time': '10:30:00',
                    'reason': 'Admin test',
                }, format='json').status_code,
                status.HTTP_403_FORBIDDEN,
            )

            # > 3 days back -> 400
            self.client.force_authenticate(user=self.emp_user)
            self.assertEqual(
                self.client.post('/api/attendance/late-arrival-requests/', {
                    'requested_date': '2083-09-15',
                    'expected_arrival_time': '10:30:00',
                    'reason': 'Too old',
                }, format='json').status_code,
                status.HTTP_400_BAD_REQUEST,
            )

            # Future date (advance notice) -> 201
            r1 = self.client.post('/api/attendance/late-arrival-requests/', {
                'requested_date': '2083-09-22',
                'expected_arrival_time': '10:15:00',
                'reason': 'Bank work',
            }, format='json')
            self.assertEqual(r1.status_code, status.HTTP_201_CREATED)

            # Duplicate active -> 409
            self.assertEqual(
                self.client.post('/api/attendance/late-arrival-requests/', {
                    'requested_date': '2083-09-22',
                    'expected_arrival_time': '10:30:00',
                    'reason': 'Duplicate',
                }, format='json').status_code,
                status.HTTP_409_CONFLICT,
            )

            # Employee cannot self-approve -> 403
            self.assertEqual(
                self.client.patch(f"/api/attendance/late-arrival-requests/{r1.data['id']}/action/", {
                    'status': 'approved',
                }, format='json').status_code,
                status.HTTP_403_FORBIDDEN,
            )

            # Admin rejects -> employee can re-submit
            self.client.force_authenticate(user=self.admin_user)
            self.assertEqual(
                self.client.patch(f"/api/attendance/late-arrival-requests/{r1.data['id']}/action/", {
                    'status': 'rejected',
                    'admin_note': 'Morning standup required',
                }, format='json').status_code,
                status.HTTP_200_OK,
            )

            self.client.force_authenticate(user=self.emp_user)
            r2 = self.client.post('/api/attendance/late-arrival-requests/', {
                'requested_date': '2083-09-22',
                'expected_arrival_time': '10:00:00',
                'reason': 'Rescheduled earlier',
            }, format='json')
            self.assertEqual(r2.status_code, status.HTTP_201_CREATED)











