from apscheduler.schedulers.background import BackgroundScheduler
from django.core.management import call_command
import atexit

def run_reminder_command():
    print("[Scheduler] Running daily calendar event reminders...")
    try:
        call_command('send_event_reminders')
    except Exception as e:
        print(f"[Scheduler] Error running send_event_reminders: {e}")


def run_auto_checkout_command():
    try:
        call_command('process_auto_checkout')
    except Exception as e:
        print(f"[Scheduler] Error running process_auto_checkout: {e}")


def start():
    scheduler = BackgroundScheduler(timezone="Asia/Kathmandu")
    # Run once every day at 00:01 (1 minute past midnight)
    scheduler.add_job(
        run_reminder_command, 
        'cron', 
        hour=0, 
        minute=1, 
        id='calendar_reminders_job', 
        replace_existing=True
    )
    # Process auto check-outs every 5 minutes (complements cPanel cron in production)
    scheduler.add_job(
        run_auto_checkout_command,
        'interval',
        minutes=5,
        id='attendance_auto_checkout_job',
        replace_existing=True
    )
    scheduler.start()
    print("[Scheduler] Started successfully: Calendar reminders (00:01 daily) & Auto check-out (every 5 min).")
    
    # Shut down scheduler gracefully when Django exits
    atexit.register(lambda: scheduler.shutdown(wait=False))
