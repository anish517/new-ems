from django.core.management.base import BaseCommand
from organization.models import OrganizationSettings
from attendance.schedule_utils import sync_auto_checkout_for_org


class Command(BaseCommand):
    help = (
        "Automatically checks out open attendance sessions for organizations "
        "configured with checkout_mode='auto' once check_out_time has passed."
    )

    def handle(self, *args, **options):
        total_closed = 0
        settings_qs = OrganizationSettings.objects.filter(
            checkout_mode="auto", check_out_time__isnull=False
        ).select_related("organization")

        for org_settings in settings_qs:
            closed = sync_auto_checkout_for_org(
                organization=org_settings.organization,
                org_settings=org_settings,
                send_notifications=True,
            )
            total_closed += closed

        self.stdout.write(
            self.style.SUCCESS(
                f"Auto check-out processed {settings_qs.count()} organization(s); "
                f"closed {total_closed} open session(s)."
            )
        )
