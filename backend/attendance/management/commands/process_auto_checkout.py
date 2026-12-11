from django.core.management.base import BaseCommand


class Command(BaseCommand):
    help = (
        "No-op: Auto check-out is now foreground GPS-verified in the app "
        "so overtime and geofence verification are always respected."
    )

    def handle(self, *args, **options):
        self.stdout.write(
            self.style.SUCCESS(
                "Auto check-out is foreground GPS-verified in the app; "
                "server-side blind auto-close is disabled (closed 0 sessions)."
            )
        )
