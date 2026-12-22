mod inspire;

use laravel::schedule::{self, Schedule};

#[schedule::tasks]
fn schedule(schedule: &mut Schedule) {
    schedule.command("inspire").hourly();

    // Writes storage/app/markers/schedule; the NixOS VM test checks for it.
    schedule.call(write_schedule_marker).every_minute();
}

async fn write_schedule_marker() -> laravel::Result<()> {
    crate::jobs::write_marker("schedule").await
}
