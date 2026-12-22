mod inspire;

use laravel::schedule::{self, Schedule};

#[schedule::tasks]
fn schedule(schedule: &mut Schedule) {
    schedule.command("inspire").hourly();

    // Writes storage/app/markers/schedule; the NixOS VM test checks for it.
    schedule.call(write_schedule_marker).every_minute();

    // Runs past the minute boundary; the VM test checks that the other tasks still run every minute.
    schedule.call(write_slow_marker).every_minute();
}

async fn write_schedule_marker() -> laravel::Result<()> {
    crate::jobs::write_marker("schedule").await
}

async fn write_slow_marker() -> laravel::Result<()> {
    tokio::time::sleep(std::time::Duration::from_secs(90)).await;
    crate::jobs::write_marker("slow").await
}
