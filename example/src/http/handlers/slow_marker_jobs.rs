use laravel::prelude::*;
use serde_json::{Value, json};

use crate::jobs::WriteSlowMarker;

pub async fn store() -> laravel::Result<Json<Value>> {
    WriteSlowMarker { seconds: 45 }.dispatch().await?;

    Ok(Json(json!({ "queued": true })))
}
