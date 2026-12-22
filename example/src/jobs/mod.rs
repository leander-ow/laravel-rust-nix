//! Demo job for the NixOS VM test: proves that a queue worker picks up jobs
//! dispatched over HTTP and can write to `storage/`.

use laravel::queue::{Queueable, job};

#[derive(Queueable)]
pub struct WriteMarker {
    /// File name under `storage/app/markers/`.
    pub name: String,
}

#[job(name = "markers.write")]
impl WriteMarker {
    async fn handle(self) -> laravel::Result<()> {
        write_marker(&self.name).await
    }
}

/// Runs for longer than systemd's default stop timeout, so the VM test can check that a deploy
/// lets running jobs finish. Writes `slow-job-started` first and `slow-job` when done.
#[derive(Queueable)]
pub struct WriteSlowMarker {
    pub seconds: u64,
}

#[job(name = "markers.write-slow")]
impl WriteSlowMarker {
    async fn handle(self) -> laravel::Result<()> {
        write_marker("slow-job-started").await?;
        tokio::time::sleep(std::time::Duration::from_secs(self.seconds)).await;
        write_marker("slow-job").await
    }
}

/// Writes `storage/app/markers/<name>` with the current time.
pub async fn write_marker(name: &str) -> laravel::Result<()> {
    let dir = laravel::config().app.storage_path("app/markers");
    tokio::fs::create_dir_all(&dir).await?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    tokio::fs::write(dir.join(name), format!("{now}\n")).await?;
    tracing::info!(marker = name, "wrote marker");
    Ok(())
}
