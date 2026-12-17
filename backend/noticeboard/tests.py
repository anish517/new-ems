from datetime import timedelta

from django.test import TestCase
from django.utils import timezone
from rest_framework import status
from rest_framework.test import APIClient

from authentication.models import Account
from noticeboard.models import CompanyPolicy, Notice
from organization.models import Department, Employee, Organization, Post

URL = "/api/noticeboard/policies/"
NOTICES = "/api/noticeboard/notices/"
PAYLOAD = {"title": "Leave policy", "category": "HR", "content": "Apply in advance."}


class CompanyPolicyTests(TestCase):
    def setUp(self):
        self.org = Organization.objects.create(name="Test Org")
        # Production shape: a superuser with no Employee row, admin_users empty.
        self.admin = Account.objects.create(
            email="admin@test.com", first_name="Ad", last_name="Min", is_superuser=True
        )
        dept = Department.objects.create(
            organization=self.org, department_name="Engineering"
        )
        post = Post.objects.create(department=dept, title="Developer")
        self.user = Account.objects.create(
            email="user@test.com", first_name="Regular", last_name="Employee"
        )
        Employee.objects.create(user=self.user, post=post, employee_type="full_time")

    def client_for(self, user):
        client = APIClient(raise_request_exception=False)
        client.force_authenticate(user)
        return client

    def titles(self, user, **params):
        res = self.client_for(user).get(URL, params)
        self.assertEqual(res.status_code, status.HTTP_200_OK)
        return [p["title"] for p in res.data["results"]]

    def test_superuser_without_employee_can_create_policy(self):
        res = self.client_for(self.admin).post(URL, PAYLOAD, format="json")
        self.assertEqual(res.status_code, status.HTTP_201_CREATED)
        policy = CompanyPolicy.objects.get()
        self.assertEqual(policy.organization, self.org)
        self.assertEqual(policy.created_by, self.admin)

    def test_created_policy_is_visible_to_admin_and_employee(self):
        CompanyPolicy.objects.create(organization=self.org, title="P", content="c")
        self.assertEqual(self.titles(self.admin), ["P"])
        self.assertEqual(self.titles(self.user), ["P"])

    def test_policies_are_not_filtered_by_fiscal_period(self):
        policy = CompanyPolicy.objects.create(
            organization=self.org, title="P", content="c"
        )
        CompanyPolicy.objects.filter(pk=policy.pk).update(
            created_at=timezone.now() - timedelta(days=400)
        )
        self.assertEqual(
            self.titles(self.user, nepali_year=2083, nepali_month=9), ["P"]
        )

    def test_employee_cannot_create_policy(self):
        res = self.client_for(self.user).post(URL, PAYLOAD, format="json")
        self.assertEqual(res.status_code, status.HTTP_403_FORBIDDEN)
        self.assertFalse(CompanyPolicy.objects.exists())

    def test_policy_detail_is_scoped_to_own_organization(self):
        other = Organization.objects.create(name="Other Org")
        mine = CompanyPolicy.objects.create(
            organization=self.org, title="M", content="c"
        )
        theirs = CompanyPolicy.objects.create(
            organization=other, title="T", content="c"
        )
        org_admin = Account.objects.create(
            email="orgadmin@test.com", first_name="Org", last_name="Admin"
        )
        self.org.admin_users.add(org_admin)

        self.assertEqual(
            self.client_for(self.user).get(f"{URL}{mine.pk}/").status_code, 200
        )
        self.assertEqual(
            self.client_for(self.user).get(f"{URL}{theirs.pk}/").status_code, 404
        )
        client = self.client_for(org_admin)
        edit = {"title": "X"}
        self.assertEqual(
            client.patch(f"{URL}{mine.pk}/", edit, format="json").status_code, 200
        )
        self.assertEqual(
            client.patch(f"{URL}{theirs.pk}/", edit, format="json").status_code, 404
        )
        self.assertEqual(client.delete(f"{URL}{theirs.pk}/").status_code, 404)

    def test_superuser_can_edit_and_delete_policy(self):
        policy = CompanyPolicy.objects.create(
            organization=self.org, title="P", content="c"
        )
        client = self.client_for(self.admin)
        url = f"{URL}{policy.pk}/"
        self.assertEqual(
            client.patch(url, {"title": "X"}, format="json").status_code, 200
        )
        self.assertEqual(client.delete(url).status_code, 204)

    def test_employee_can_read_but_not_change_notices(self):
        notice = Notice.objects.create(organization=self.org, title="N")
        client = self.client_for(self.user)
        url = f"{NOTICES}{notice.pk}/"
        self.assertEqual(client.get(NOTICES).status_code, 200)
        self.assertEqual(client.get(url).status_code, 200)
        edit = {"title": "X"}
        self.assertEqual(client.post(NOTICES, edit, format="json").status_code, 403)
        self.assertEqual(client.patch(url, edit, format="json").status_code, 403)
        self.assertEqual(client.delete(url).status_code, 403)

    def test_managers_can_change_notices(self):
        hr = Account.objects.create(
            email="hr@test.com", first_name="H", last_name="R", is_hr=True
        )
        Employee.objects.create(
            user=hr, post=Post.objects.get(), employee_type="full_time"
        )
        for user in (self.admin, hr):
            client = self.client_for(user)
            res = client.post(NOTICES, {"title": "N"}, format="json")
            self.assertEqual(res.status_code, 201)
            url = f"{NOTICES}{res.data['id']}/"
            self.assertEqual(
                client.patch(url, {"title": "X"}, format="json").status_code, 200
            )
            self.assertEqual(client.delete(url).status_code, 204)


class CompanyPolicyWithoutOrganizationTests(TestCase):
    def test_create_is_a_400(self):
        admin = Account.objects.create(
            email="admin@test.com", first_name="Ad", last_name="Min", is_superuser=True
        )
        client = APIClient(raise_request_exception=False)
        client.force_authenticate(admin)
        res = client.post(URL, PAYLOAD, format="json")
        self.assertEqual(res.status_code, status.HTTP_400_BAD_REQUEST)
