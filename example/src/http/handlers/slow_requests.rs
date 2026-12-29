use laravel::prelude::*;
use serde_json::{Value, json};

use crate::jobs::write_marker;

/// Takes 5 s to answer, so the NixOS VM test can stop the server while it runs.
/// Writes `slow-request-started` first.
pub async fn show() -> laravel::Result<Json<Value>> {
    write_marker("slow-request-started").await?;
    tokio::time::sleep(std::time::Duration::from_secs(5)).await;

    Ok(Json(json!({ "finished": true })))
}
