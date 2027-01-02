use laravel::db::Transaction;

// Added to the example app for the deploy test in tests/basic.nix: the table
// exists only after a deploy of the new version ran its migrations.
pub async fn migrate(tx: &mut Transaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("deploy_checks", |table| {
            table.id();
            table.timestamps();
        })
        .await
}
