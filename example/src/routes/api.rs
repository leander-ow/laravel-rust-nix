use laravel::lang;
use laravel::prelude::*;
use serde_json::json;

use crate::http::handlers::{marker_jobs, slow_marker_jobs, slow_requests};

pub fn routes(route: &mut Router) {
    // `build` is set at compile time; the NixOS VM test deploys a build with a
    // different one and checks that the new binary answers.
    route.get("/version", async || {
        Json(json!({ "laravel": laravel::VERSION, "build": option_env!("EXAMPLE_BUILD") }))
    });

    // Translated by lang/de.json; the NixOS VM test checks the app finds it.
    route.get("/greeting", async || {
        Json(json!({ "greeting": lang::get!("Hello from Nix") }))
    });

    // Queues a job that writes storage/app/markers/job; the NixOS VM test uses it.
    route.post("/markers/job", marker_jobs::store);

    // Queues a job that runs for 45 s; the NixOS VM test deploys while it runs.
    route.post("/markers/slow-job", slow_marker_jobs::store);

    // Answers after 5 s; the NixOS VM test stops the web server while it runs.
    route.get("/slow-request", slow_requests::show);
}
