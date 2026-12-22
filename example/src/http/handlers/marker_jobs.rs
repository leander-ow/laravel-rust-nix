use laravel::prelude::*;
use serde_json::{Value, json};

use crate::jobs::WriteMarker;

pub async fn store() -> laravel::Result<Json<Value>> {
    WriteMarker { name: "job".into() }.dispatch().await?;

    Ok(Json(json!({ "queued": true })))
}
