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

/// Created by the VM test once it no longer needs the slow task. A deploy waits for running
/// scheduled tasks until systemd kills the scheduler after 30 s, so the task stops early.
const STOP_SLOW_MARKER: &str = "app/markers/stop-slow";

async fn write_schedule_marker() -> laravel::Result<()> {
    crate::jobs::write_marker("schedule").await
}

async fn write_slow_marker() -> laravel::Result<()> {
    let stop = laravel::config().app.storage_path(STOP_SLOW_MARKER);
    for _ in 0..90 {
        if tokio::fs::try_exists(&stop).await? {
            return Ok(());
        }
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
    }
    crate::jobs::write_marker("slow").await
}
