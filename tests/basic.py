import json
import shlex

def wait_for_app(app, port, workers=1):
    machine.wait_for_unit(f"laravel-rust-{app}-setup.service")
    machine.wait_for_unit(f"laravel-rust-{app}.service")
    for n in range(1, workers + 1):
        machine.wait_for_unit(f"laravel-rust-{app}-queue-{n}.service")
    machine.wait_for_open_port(port)

def main_pid(unit):
    return machine.succeed(f"systemctl show -P MainPID {unit}").strip()

def started_at(unit):
    return machine.succeed(f"systemctl show -P ExecMainStartTimestampMonotonic {unit}").strip()

def marker_times(path):
    """The times, in seconds since the epoch, that a marker file recorded; [] if missing."""
    return [int(line) for line in machine.succeed(f"cat {path} 2>/dev/null || true").split()]

def stop_began(unit):
    """When the unit last left the active state, in seconds since the epoch."""
    return float(
        machine.succeed(
            f'date -d "$(systemctl show -P ActiveExitTimestamp --timestamp=us+utc {unit})" +%s.%N'
        )
    )

def switch(generation):
    machine.succeed(f"{generation}/bin/switch-to-configuration test")
    wait_for_app("example", 8000, workers=2)
    machine.wait_for_unit("laravel-rust-example-scheduler.service")
    machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8000/up")

def greeting():
    return json.loads(machine.succeed("curl -fsS http://localhost:8000/api/greeting"))["greeting"]

def build():
    return json.loads(machine.succeed("curl -fsS http://localhost:8000/api/version"))["build"]

def has_table(table):
    found = machine.succeed(
        "runuser -u postgres -- psql -d laravel-example -tAc "
        f"\"SELECT to_regclass('public.{table}') IS NOT NULL\""
    ).strip()
    return found == "t"

def environ(pid):
    return machine.succeed(f"tr '\\0' '\\n' < /proc/{pid}/environ")

machine.wait_for_unit("multi-user.target")
wait_for_app("example", 8000, workers=2)
wait_for_app("second", 8001)

with subtest("the package contains the binary, the frontend build and the views"):
    machine.succeed(f"test -x {EXAMPLE_EXE}")
    machine.succeed(f"test -f {EXAMPLE_SHARE}/public/build/manifest.json")
    machine.succeed(f"test -f {EXAMPLE_SHARE}/resources/views/app.html")
    machine.succeed(f"test -f {EXAMPLE_SHARE}/lang/de.json")

with subtest("the app reads its translations from lang/"):
    assert greeting() == "Hallo von Nix", greeting()

with subtest("the web server answers on /up and /"):
    machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8000/up")
    machine.succeed("curl -fsS -o /dev/null http://localhost:8000/")

with subtest("nginx proxies to the app"):
    machine.wait_for_unit("nginx.service")
    machine.succeed("curl -fsS -o /dev/null http://localhost/up")

with subtest("migrations ran and the tables exist"):
    for db in ["laravel-example", "laravel-second"]:
        tables = machine.succeed(f"sudo -u postgres psql -d {db} -tAc '\\dt'")
        for table in ["users", "sessions", "cache", "jobs"]:
            assert table in tables, f"{table} missing in {db}: {tables}"

with subtest("a job dispatched over HTTP is processed by the queue worker"):
    machine.succeed("curl -fsS -X POST http://localhost:8000/api/markers/job")
    machine.wait_until_succeeds(f"test -f {EXAMPLE_STORAGE}/app/markers/job", timeout=30)

with subtest("no secret from the environment files is in the Nix store"):
    secrets = {}
    for app in ["example", "second"]:
        for var in ["APP_KEY", "CANARY_SECRET"]:
            value = machine.succeed(f"sed -n 's/^{var}=//p' /run/secrets/{app}.env").strip()
            assert value, f"{var} missing in /run/secrets/{app}.env"
            secrets[value] = f"{var} of {app}"
    # Control: a value that the unit files do contain, so a search that finds
    # nothing at all fails. All values go through the store in one pass, which
    # takes as long as searching for one.
    control = "SERVER_PORT=8001"
    needles = " ".join(shlex.quote(value) for value in [control, *secrets])
    machine.succeed(f"printf '%s\\n' {needles} > /tmp/needles")
    hits = machine.succeed(
        "nix-store -qR /run/current-system | xargs grep -rosF -f /tmp/needles || true"
    )
    # grep -o prints path:match; store paths contain no colon.
    found = {}
    for line in hits.splitlines():
        path, match = line.split(":", 1)
        found.setdefault(match, set()).add(path)
    assert control in found, "the store search finds nothing at all"
    leaked = [f"{secrets[value]} in {sorted(found[value])}" for value in secrets if value in found]
    assert not leaked, f"secrets found in the store: {leaked}"

with subtest("two apps run side by side"):
    machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8001/up")
    machine.succeed("id laravel-example && id laravel-second")
    assert "laravel-second" in machine.succeed(f"stat -c %U {SECOND_STORAGE}")

with subtest("the web server listens on 127.0.0.1 only by default"):
    local = machine.succeed("ss -Htln 'sport = :8000' | awk '{print $4}'").split()
    assert local == ["127.0.0.1:8000"], local

with subtest("environment sets variables for every process"):
    for unit in ["laravel-rust-example.service", "laravel-rust-example-queue-2.service"]:
        env = environ(main_pid(unit))
        for line in [
            "DEMO_STRING=from nix",
            "DEMO_INT=3",
            "DEMO_BOOL=true",
            "APP_ENV=production",
        ]:
            assert line in env, f"{line} missing for {unit}"

with subtest("the scheduler can be turned off"):
    machine.fail("systemctl cat laravel-rust-second-scheduler.service")
    machine.succeed("systemctl is-active laravel-rust-example-scheduler.service")

with subtest("the app runs as its own user and can only write to its data directory"):
    pid = main_pid("laravel-rust-example.service")
    assert machine.succeed(f"ps -o user= -p {pid}").strip() == "laravel-example"
    machine.succeed(f"nsenter -t {pid} -m -- touch {EXAMPLE_STORAGE}/write-test")
    machine.fail(f"nsenter -t {pid} -m -- touch /var/lib/escape")
    machine.fail(f"nsenter -t {pid} -m -- touch /etc/escape")

with subtest("a crashed web server is restarted"):
    pid = main_pid("laravel-rust-example.service")
    machine.succeed(f"kill -9 {pid}")
    machine.wait_until_succeeds(
        f"[ \"$(systemctl show -P MainPID laravel-rust-example.service)\" != {pid} ]"
        " && curl -fsS -o /dev/null http://127.0.0.1:8000/up",
        timeout=30,
    )

with subtest("stopping the web server lets a running request finish"):
    # The request takes 5 s. A server that is killed answers nothing, one that
    # stops waiting too early answers 503.
    machine.succeed(
        "curl -sS -o /tmp/slow-request.json -w '%{http_code}' "
        "http://localhost:8000/api/slow-request > /tmp/slow-request.status 2>&1 &"
    )
    machine.wait_until_succeeds(
        f"test -f {EXAMPLE_STORAGE}/app/markers/slow-request-started", timeout=30
    )
    machine.succeed("systemctl restart laravel-rust-example.service")
    machine.wait_until_succeeds("test -s /tmp/slow-request.status", timeout=30)
    status = machine.succeed("cat /tmp/slow-request.status")
    assert status == "200", f"the request was cut off: {status}"
    assert json.loads(machine.succeed("cat /tmp/slow-request.json"))["finished"]
    wait_for_app("example", 8000, workers=2)

# Runs late, so the minutes it waits for pass during the subtests above: the
# scheduler has been running since boot, and the markers record every run.
with subtest("scheduled tasks run every minute, even while one is still running"):
    schedule = f"{EXAMPLE_STORAGE}/app/markers/schedule"
    machine.wait_until_succeeds(f'[ "$(wc -l < {schedule})" -ge 2 ]', timeout=150)
    first, second = marker_times(schedule)[:2]
    assert 50 <= second - first <= 70, f"the runs are {second - first} s apart"
    # The slow task started with the first run and finishes 90 s later. A
    # scheduler that waited for it would start the second run only after that.
    slow = marker_times(f"{EXAMPLE_STORAGE}/app/markers/slow")
    assert not slow or slow[0] > second, "the second run waited for the slow task"
    # Stops the slow task within a second. Otherwise one is always running, and
    # every later deploy waits 30 s until systemd kills the scheduler.
    machine.succeed(
        f"runuser -u laravel-example -- touch {EXAMPLE_STORAGE}/app/markers/stop-slow"
    )

with subtest("deploying a new version keeps storage/ and restarts every process"):
    assert build() is None, "the first generation already runs the new version"
    assert not has_table("deploy_checks"), "the new migration ran before the deploy"
    machine.succeed(f"echo upload > {EXAMPLE_STORAGE}/app/upload.txt")
    workers = [
        "laravel-rust-example-queue-1.service",
        "laravel-rust-example-queue-2.service",
    ]
    processes = [
        "laravel-rust-example.service",
        *workers,
        "laravel-rust-example-scheduler.service",
    ]
    before = {unit: main_pid(unit) for unit in processes}
    # Laravel wants the stop timeout above twice the longest job timeout (60 s by
    # default). This checks the setting; the slow job below checks the behaviour.
    for unit in workers:
        timeout = machine.succeed(f"systemctl show -P TimeoutStopUSec {unit}").strip()
        assert timeout == "2min 30s", f"{unit} has a stop timeout of {timeout}"
    # A worker that stops lets its running job finish, which here takes 5 s.
    machine.succeed("curl -fsS -X POST http://localhost:8000/api/markers/slow-job")
    machine.wait_until_succeeds(
        f"test -f {EXAMPLE_STORAGE}/app/markers/slow-job-started", timeout=30
    )
    setup_before = started_at("laravel-rust-example-setup.service")
    second_before = main_pid("laravel-rust-second.service")

    switch("/run/booted-system/specialisation/v2")

    assert EXAMPLE_V2 in machine.succeed(f"readlink {EXAMPLE_DATA}/public")
    assert EXAMPLE_V2 in machine.succeed(f"readlink {EXAMPLE_DATA}/lang")
    setup_after = started_at("laravel-rust-example-setup.service")
    assert setup_after != setup_before, "migrations did not run again"
    assert build() == "v2", "the web server still runs the old binary"
    assert has_table("deploy_checks"), "the new migration did not run"
    for unit, pid in before.items():
        assert main_pid(unit) != pid, f"{unit} was not restarted"
    # The job must have finished after both workers began to stop. If it finished
    # before, the deploy stopped an idle worker and proved nothing.
    finished = float(machine.succeed(f"stat -c %.6Y {EXAMPLE_STORAGE}/app/markers/slow-job"))
    stopped = max(stop_began(unit) for unit in workers)
    assert finished > stopped, "the slow job finished before the workers stopped"
    second_after = main_pid("laravel-rust-second.service")
    assert second_after == second_before, "the other app was restarted"
    machine.succeed(f"grep -q upload {EXAMPLE_STORAGE}/app/upload.txt")
    machine.succeed(f"rm {EXAMPLE_STORAGE}/app/markers/job")
    machine.succeed("curl -fsS -X POST http://localhost:8000/api/markers/job")
    machine.wait_until_succeeds(f"test -f {EXAMPLE_STORAGE}/app/markers/job", timeout=30)

with subtest("rolling back to the previous generation works with no extra steps"):
    switch("/run/booted-system")
    assert EXAMPLE in machine.succeed(f"readlink {EXAMPLE_DATA}/public")
    # The old binary does not know the new migration; its migrate must still
    # succeed (switch waits for the setup unit) and leave the table alone.
    assert build() is None, "the web server still runs the new binary"
    assert has_table("deploy_checks"), "the rollback reverted a migration"
    machine.succeed(f"grep -q upload {EXAMPLE_STORAGE}/app/upload.txt")

with subtest("a deploy without translations removes the lang/ link"):
    switch("/run/booted-system/specialisation/no-lang")
    assert EXAMPLE_NO_LANG in machine.succeed(f"readlink {EXAMPLE_DATA}/public")
    machine.fail(f"test -e {EXAMPLE_DATA}/lang || test -L {EXAMPLE_DATA}/lang")
    assert greeting() == "Hello from Nix", greeting()
    switch("/run/booted-system")
    assert greeting() == "Hallo von Nix", greeting()

with subtest("failed migrations keep the web server and workers down"):
    # switch-to-configuration exits non-zero because the setup unit fails.
    machine.execute(
        "/run/booted-system/specialisation/broken-db/bin/switch-to-configuration test"
    )
    # The setup unit retries instead of staying failed.
    machine.wait_until_succeeds(
        '[ "$(systemctl show -P NRestarts laravel-rust-example-setup.service)" -ge 1 ]',
        timeout=30,
    )
    machine.fail("systemctl is-active laravel-rust-example-setup.service")
    machine.fail("systemctl is-active laravel-rust-example.service")
    machine.fail("systemctl is-active laravel-rust-example-queue-1.service")
    machine.fail("curl -fsS -o /dev/null http://127.0.0.1:8000/up")
    machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8001/up")
    switch("/run/booted-system")

with subtest("the helper runs app commands as the app user"):
    # migrate:status only connects because peer authentication accepts the app user.
    status = machine.succeed("laravel-rust-example migrate:status")
    assert "create_jobs_table" in status, status

with subtest("the app starts on its own once a database that was down at boot comes back"):
    # Refusing connections stands in for an external database that is not up yet.
    allow = "sudo -u postgres psql -c 'ALTER DATABASE \"laravel-example\" ALLOW_CONNECTIONS {}'"
    machine.succeed(allow.format("false"))
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.wait_until_succeeds(
        '[ "$(systemctl show -P NRestarts laravel-rust-example-setup.service)" -ge 1 ]',
        timeout=60,
    )
    machine.fail("systemctl is-active laravel-rust-example.service")
    machine.fail("systemctl is-active laravel-rust-example-scheduler.service")
    # The other app has its own database and is not affected.
    wait_for_app("second", 8001)
    machine.succeed(allow.format("true"))
    # The longest retry interval is a minute.
    machine.wait_until_succeeds("curl -fsS -o /dev/null http://127.0.0.1:8000/up", timeout=90)
    for unit in [
        "laravel-rust-example-queue-1.service",
        "laravel-rust-example-queue-2.service",
        "laravel-rust-example-scheduler.service",
    ]:
        machine.wait_for_unit(unit)
