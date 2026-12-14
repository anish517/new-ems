from django.db import migrations, models, transaction


def _time_to_seconds(t):
    if t is None:
        return None
    return t.hour * 3600 + t.minute * 60 + t.second


def _is_near_duplicate_checkin(t1, t2, tolerance_seconds=10):
    s1 = _time_to_seconds(t1)
    s2 = _time_to_seconds(t2)
    if s1 is None or s2 is None:
        return False
    return abs(s1 - s2) <= tolerance_seconds


def deduplicate_attendance_and_checkins(apps, schema_editor):
    """
    Safely merges any race-condition duplicate Attendance rows for the same
    (organization, employee, date) before adding the partial UniqueConstraint,
    and removes phantom duplicate open CheckInOut rows created at the same
    timestamp as a closed session (e.g., 23 Mangsir double row / 24 Mangsir phantom No Out).
    """
    with transaction.atomic():
        Attendance = apps.get_model('attendance', 'Attendance')
        CheckInOut = apps.get_model('attendance', 'CheckInOut')

        # ── Pass 1: Merge duplicate active Attendance rows on same (org, emp, date) ──
        groups = {}
        for att in Attendance.objects.filter(is_deleted=False).order_by('id'):
            key = (att.organization_id, att.employee_id, str(att.date))
            groups.setdefault(key, []).append(att)

        for rows in groups.values():
            if len(rows) <= 1:
                continue

            # Pick the best keeper: prefer a row with at least one closed CheckInOut,
            # then one with photos, then earliest id.
            def _rank(att):
                cios = list(CheckInOut.objects.filter(attendance_id=att.id))
                closed_cnt = sum(1 for c in cios if c.check_out is not None)
                has_photo = int(bool(att.check_in_photo or att.check_out_photo))
                return (closed_cnt > 0, closed_cnt, has_photo, -att.id)

            rows_sorted = sorted(rows, key=_rank, reverse=True)
            keeper = rows_sorted[0]
            keeper_cios = list(CheckInOut.objects.filter(attendance_id=keeper.id).order_by('id'))
            keeper_dirty = False

            for dup in rows_sorted[1:]:
                # Copy over missing metadata onto keeper
                for field in (
                    'check_in_lat',
                    'check_in_lng',
                    'check_in_photo',
                    'check_out_lat',
                    'check_out_lng',
                    'check_out_photo',
                ):
                    if not getattr(keeper, field) and getattr(dup, field):
                        setattr(keeper, field, getattr(dup, field))
                        keeper_dirty = True
                if dup.is_remote is False and keeper.is_remote is not False:
                    keeper.is_remote = False
                    keeper_dirty = True

                # Re-attach distinct CheckInOut rows; drop race-duplicate CheckInOut rows
                for cio in CheckInOut.objects.filter(attendance_id=dup.id).order_by('id'):
                    matching = next(
                        (k for k in keeper_cios if _is_near_duplicate_checkin(k.check_in, cio.check_in)),
                        None,
                    )
                    if matching is not None:
                        if matching.check_out is None and cio.check_out is not None:
                            matching.check_out = cio.check_out
                            matching.is_auto_checked_out = cio.is_auto_checked_out
                            matching.overtime_minutes = cio.overtime_minutes
                            matching.save(
                                update_fields=['check_out', 'is_auto_checked_out', 'overtime_minutes']
                            )
                        cio.delete()
                    else:
                        cio.attendance_id = keeper.id
                        cio.save(update_fields=['attendance'])
                        keeper_cios.append(cio)

                dup.delete()

            if keeper_dirty:
                keeper.save()

        # ── Pass 2: Clean phantom duplicate open CheckInOut rows within same Attendance ──
        open_att_ids = (
            CheckInOut.objects.filter(check_out__isnull=True, attendance__is_deleted=False)
            .values_list('attendance_id', flat=True)
            .distinct()
        )
        for att_id in open_att_ids:
            cios = list(CheckInOut.objects.filter(attendance_id=att_id).order_by('id'))
            if len(cios) <= 1:
                continue

            closed_cios = [c for c in cios if c.check_out is not None]
            open_cios = [c for c in cios if c.check_out is None]

            kept_open = []
            for oc in open_cios:
                # If a closed session already exists with the same check-in (±10s), drop the phantom open row
                if any(_is_near_duplicate_checkin(oc.check_in, cc.check_in) for cc in closed_cios):
                    oc.delete()
                    continue
                # If multiple open rows exist with the same check-in (±10s), keep only one
                if any(_is_near_duplicate_checkin(oc.check_in, ko.check_in) for ko in kept_open):
                    oc.delete()
                    continue
                kept_open.append(oc)


class Migration(migrations.Migration):
    atomic = False

    dependencies = [
        ('attendance', '0016_workactivitylog'),
    ]

    operations = [
        migrations.RunPython(
            deduplicate_attendance_and_checkins,
            migrations.RunPython.noop,
        ),
        migrations.AddConstraint(
            model_name='attendance',
            constraint=models.UniqueConstraint(
                condition=models.Q(('is_deleted', False)),
                fields=('organization', 'employee', 'date'),
                name='unique_active_attendance_per_employee_day',
            ),
        ),
    ]
