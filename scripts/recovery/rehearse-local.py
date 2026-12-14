#!/usr/bin/env python3
"""Run ZooGet recovery fixtures on a disposable, Unix-socket-only PostgreSQL cluster."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import time


HERE = Path(__file__).resolve().parent
SEED = "zooget_recovery_seed"
STAGING = ("zooget_recovery_source", "zooget_recovery_target")
PILOT = ("zooget_recovery_pilot_source", "zooget_recovery_pilot_target")
REFUNDS = ("zooget_recovery_refunds_source", "zooget_recovery_refunds_target")
SCHEMAS = "'public', 'auth', 'storage', 'zooget_private', 'pgmq'"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def seconds_since(start):
    return round(time.monotonic() - start, 3)


def fingerprint_bytes(path):
    digest = hashlib.sha256()
    with path.open("rb") as data:
        for block in iter(lambda: data.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


class Cluster:
    def __init__(self, binaries, socket_dir, port):
        self.binaries = binaries.resolve(strict=True)
        self.socket_dir = socket_dir.resolve(strict=True)
        require(self.socket_dir.is_dir(), "Supply the directory containing the private database socket")
        require(self.socket_dir.stat().st_uid == os.getuid() and not self.socket_dir.stat().st_mode & 0o077,
                "The rehearsal socket directory must be owned by the current user and private")
        require(stat.S_ISSOCK((self.socket_dir / f".s.PGSQL.{port}").stat().st_mode), "No PostgreSQL socket at that address")
        self.options = ["--host", str(self.socket_dir), "--port", str(port), "--username", "postgres", "--no-password"]
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("PG")}
        self.env.update(PGCONNECT_TIMEOUT="5", PGTZ="UTC", PGOPTIONS="-c statement_timeout=30000")

    def run(self, program, args, label, *, stdin=None, expected_error=None):
        run = subprocess.run([str(self.binaries / program), *args], env=self.env,
                             input=stdin, text=True, capture_output=True, timeout=60)
        if expected_error is not None:
            require(run.returncode != 0 and expected_error in run.stderr,
                    f"{label} did not fail for the expected reason")
            return ""
        if run.returncode != 0:
            errors = [line for line in run.stderr.splitlines() if re.search(r"\b(error|fatal|panic):", line, re.I)]
            detail = errors[-1] if errors else "no database error message"
            raise RuntimeError(f"{label} failed with exit {run.returncode}: {detail[:280]}")
        return run.stdout

    def query(self, database, statement):
        return self.run("psql", ["-XqAt", *self.options, "--dbname", database, "-v", "ON_ERROR_STOP=1"],
                        f"Verify {database}", stdin=statement).strip()

    def fixture(self, database, filename, parameter, phase, *, evidence=None, expected_error=None):
        args = ["-XqAt", *self.options, "--dbname", database, "-v", f"{parameter}={phase}"]
        if evidence is not None:
            variable, payload = evidence
            args += ["-v", f"{variable}={json.dumps(payload)}"]
        args += ["-f", str(HERE / filename)]
        return self.run("psql", args, f"{filename} {phase}", expected_error=expected_error).strip()

    def create(self, database, template):
        self.run("createdb", [*self.options, "--maintenance-db", "postgres", "--template", template, database],
                 f"Create {database}")

    def check_seed(self):
        prepared = self.query(SEED, """
          select current_user = 'postgres' and inet_server_addr() is null
            and current_setting('listen_addresses') = ''
            and current_setting('server_version_num')::int between 170000 and 179999
            and not exists (select 1 from pg_extension where extname in ('pg_cron', 'pg_net', 'wrappers'))
            and to_regprocedure('public.get_pilot_operations_scorecard(date,date)') is not null
            and not zooget_private.production_pilot_is_designated()
            and not exists (select 1 from auth.users)
            and not exists (select 1 from storage.objects)
            and not exists (select 1 from zooget_private.checkout_orders)
            and not exists (select 1 from zooget_private.checkout_payments);
          """)
        require(prepared == "t", "Use a fresh, prepared PostgreSQL 17 ZooGet fixture without accounts, payments, Storage objects or outbound-job extensions")
        reserved = self.query(SEED, """
          select count(*) from pg_database where datname in (
            'zooget_recovery_source', 'zooget_recovery_target',
            'zooget_recovery_pilot_source', 'zooget_recovery_pilot_target',
            'zooget_recovery_refunds_source', 'zooget_recovery_refunds_target');
          """)
        require(reserved == "0", "A rehearsal database already exists. Use a fresh disposable cluster")

    def fingerprints(self, database):
        table_rows = self.query(database, rf"""
          select format(
            'select jsonb_build_array(%L, count(*), md5(coalesce(string_agg(to_jsonb(t)::text, '', '' order by to_jsonb(t)::text), ''''))) from %I.%I t;',
            n.nspname || '.' || c.relname, n.nspname, c.relname)
          from pg_class c join pg_namespace n on n.oid = c.relnamespace
          where c.relkind = 'r' and n.nspname in ({SCHEMAS})
          order by n.nspname, c.relname
          \gexec
          """)
        access = self.query(database, f"""
          select jsonb_build_array('schema', n.nspname, pg_get_userbyid(n.nspowner),
            (select jsonb_agg(to_jsonb(a) order by a.grantee, a.grantor, a.privilege_type)
             from aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a))
          from pg_namespace n where n.nspname in ({SCHEMAS}) order by n.nspname;
          select jsonb_build_array('relation', n.nspname, c.relname, c.relkind, c.relrowsecurity,
            c.relforcerowsecurity, c.relpersistence, pg_get_userbyid(c.relowner),
            (select jsonb_agg(to_jsonb(a) order by a.grantee, a.grantor, a.privilege_type)
             from aclexplode(coalesce(c.relacl,
               acldefault(case when c.relkind = 'S' then 's'::"char" else 'r'::"char" end, c.relowner))) a))
          from pg_class c join pg_namespace n on n.oid = c.relnamespace
          where n.nspname in ({SCHEMAS}) and c.relkind in ('r','v','S')
          order by n.nspname,c.relname;
          select jsonb_build_array('rpc', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid),
            p.prosecdef, p.proconfig, pg_get_userbyid(p.proowner),
            (select jsonb_agg(to_jsonb(a) order by a.grantee, a.grantor, a.privilege_type)
             from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a))
          from pg_proc p join pg_namespace n on n.oid = p.pronamespace
          where n.nspname in ('auth','zooget_private','public','pgmq') and p.prokind in ('f','p')
          order by n.nspname,p.proname,pg_get_function_identity_arguments(p.oid);
          """)
        return table_rows.splitlines(), access.splitlines()

    def archive(self, database, output, require_queue):
        start = time.monotonic()
        self.run("pg_dump", [*self.options, "--dbname", database, "--format=custom", "--file", str(output)],
                 "Create a consistent whole-database archive")
        elapsed = seconds_since(start)
        toc = self.run("pg_restore", ["--list", str(output)], "Check archive contents")
        if require_queue:
            for table in ("q_zooget_staging_razorpay_capture", "a_zooget_staging_razorpay_capture"):
                require(f"TABLE DATA pgmq {table} " in toc, "The archive did not include active and archived capture rows")
            require("SEQUENCE SET pgmq q_zooget_staging_razorpay_capture_msg_id_seq " in toc,
                    "The archive did not preserve the capture queue sequence")
        return {"bytes": output.stat().st_size, "sha256": fingerprint_bytes(output), "seconds": elapsed}

    def restore(self, database, archive):
        self.create(database, "template0")
        start = time.monotonic()
        self.run("pg_restore", [*self.options, "--dbname", database, "--exit-on-error", "--single-transaction",
                 str(archive)], "Atomically restore the disposable target")
        return seconds_since(start)

    def order_ids(self, database):
        return set(self.query(database, "select id::text from zooget_private.checkout_orders order by id;").splitlines())


def run_scenario(cluster, dest, names, payment_file, *, staged):
    source, target = names
    param = "recovery_payment_phase"
    deletion_file = "rehearse-account-deletion.sql"
    deletion_param = "recovery_deletion_phase"
    cluster.create(source, SEED)
    if staged:
        cluster.fixture(source, deletion_file, deletion_param, "seed")
    cluster.fixture(source, payment_file, param, "seed")
    baseline = cluster.fingerprints(source)
    baseline_orders = cluster.order_ids(source)
    require(bool(baseline_orders), "Expected an accepted order in the recovery point")
    archive = dest / ("staging.dump" if staged else "paid-pilot.dump")
    backup = cluster.archive(source, archive, require_queue=staged)
    evidence = json.loads(cluster.fixture(source, payment_file, param, "source"))
    deletion_receipt = None
    if staged:
        deletion_receipt = json.loads(cluster.fixture(source, deletion_file, deletion_param, "source"))
        (dest / "synthetic-deletion-receipt.json").write_text(json.dumps(deletion_receipt) + "\n")

    started = time.monotonic()
    restore_seconds = cluster.restore(target, archive)
    recovered = cluster.fingerprints(target)
    require(baseline == recovered, "Table contents, view and row-security settings, or ACL metadata drifted across restore")
    seeded_orders = cluster.order_ids(target)
    require(baseline_orders == seeded_orders, "Pre-snapshot order references drifted")
    report = json.loads(cluster.fixture(target, payment_file, param, "restore"))
    require(report == evidence, "The restored capture, refund and inventory evidence differs from the source")
    target_orders = cluster.order_ids(target)
    source_orders = cluster.order_ids(source)
    require(seeded_orders <= target_orders, "A pre-snapshot order reference disappeared during replay")

    if staged:
        cluster.fixture(target, deletion_file, deletion_param, "restore", expected_error="Source deletion sidecar does not match")
        sidecar = ("recovery_deletion_receipt", deletion_receipt)
        deletion = json.loads(cluster.fixture(target, deletion_file, deletion_param, "restore", evidence=sidecar))
        retry = json.loads(cluster.fixture(target, deletion_file, deletion_param, "restore", evidence=sidecar))
        require(deletion == retry and all(value is True for value in deletion.values()),
                "Restored deletion evidence failed its repeat check")
        report["deletionReconciliation"] = {**deletion, "missingSidecarDenied": True}

    return {
        "backup": backup, "atomicRestoreSeconds": restore_seconds,
        "restoreAndReconcileSeconds": seconds_since(started),
        "matchingTableFingerprints": len(baseline[0]), "matchingAccessRecords": len(baseline[1]),
        "preSnapshotOrdersRetained": len(seeded_orders),
        "recreatedPostSnapshotOrderReferences": len((source_orders - seeded_orders) - target_orders),
        "checks": report,
    }


def rehearse_refunds(cluster, dest):
    source, target = REFUNDS
    fixture = "rehearse-pilot-refunds.sql"
    phase = "recovery_refund_phase"
    cluster.create(source, SEED)
    cluster.fixture(source, fixture, phase, "seed")
    baseline = cluster.fingerprints(source)
    archive = dest / "paid-pilot-refunds.dump"
    backup = cluster.archive(source, archive, require_queue=False)

    outcome = json.loads(cluster.fixture(source, fixture, phase, "after"))
    evidence = outcome["evidence"]
    (dest / "synthetic-refund-evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")

    started = time.monotonic()
    restored = cluster.restore(target, archive)
    require(cluster.fingerprints(target) == baseline, "The refund restore changed snapshot data or effective access")
    failure = "Refund recovery evidence does not match the restored pending attempts"
    cluster.fixture(target, fixture, phase, "replay", expected_error=failure)
    cluster.fixture(target, fixture, phase, "replay", evidence=("recovery_refund_evidence", []), expected_error=failure)
    require(cluster.fingerprints(target) == baseline, "Rejected refund evidence changed the restored state")
    sidecar = ("recovery_refund_evidence", evidence)
    replayed = json.loads(cluster.fixture(target, fixture, phase, "replay", evidence=sidecar))
    require(replayed == outcome, "The restored refund and inventory evidence differs from the source")

    return {
        "backup": backup, "atomicRestoreSeconds": restored,
        "restoreAndReconcileSeconds": seconds_since(started),
        "matchingTableFingerprints": len(baseline[0]), "matchingAccessRecords": len(baseline[1]),
        "checks": {**outcome["checks"], "missingSidecarDenied": True, "incompleteSidecarDenied": True},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-bin", type=Path, required=True, help="Directory containing PostgreSQL 17 client executables")
    parser.add_argument("--socket-dir", type=Path, required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--output", type=Path, required=True, help="New directory for synthetic archives and an aggregate report")
    args = parser.parse_args()
    os.umask(0o077)
    cluster = Cluster(args.pg_bin, args.socket_dir, args.port)
    cluster.check_seed()
    args.output.mkdir(mode=0o700, exist_ok=False)
    report = {"scope": "isolated_local_synthetic", "managedRecoveryVerified": False}
    report["staging"] = run_scenario(cluster, args.output, STAGING, "rehearse-staging-payments.sql", staged=True)
    report["paidPilot"] = run_scenario(cluster, args.output, PILOT, "rehearse-pilot-payments.sql", staged=False)
    report["paidPilotRefunds"] = rehearse_refunds(cluster, args.output)
    proof = json.dumps(report, indent=2) + "\n"
    (args.output / "recovery-proof.json").write_text(proof)
    print(proof, end="")


if __name__ == "__main__":
    main()
