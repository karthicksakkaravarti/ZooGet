#!/usr/bin/env python3
"""Rehearse staging checkout concurrency in a disposable, Unix-socket-only PostgreSQL 17 clone."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from dataclasses import dataclass
from importlib.util import module_from_spec, spec_from_file_location
import json
from math import ceil
import os
from pathlib import Path
import select
import subprocess
from tempfile import TemporaryFile
from threading import Barrier
from time import monotonic


HERE = Path(__file__).resolve().parent
RECOVERY_SPEC = spec_from_file_location("zooget_local_recovery", HERE / "rehearse-local.py")
RECOVERY = module_from_spec(RECOVERY_SPEC)
RECOVERY_SPEC.loader.exec_module(RECOVERY)
require = RECOVERY.require

DATABASE = "zooget_checkout_concurrency"
WORKER_COUNTS = (1, 8, 16)
RICE = "49200000-0000-4000-8000-000000000001"
DAL = "49200000-0000-4000-8000-000000000002"
LAST_UNIT = "49200000-0000-4000-8000-000000000003"
PRICES = {RICE: 2500, DAL: 1700, LAST_UNIT: 900}
MIXED_ITEMS = {RICE: 1, DAL: 2}
STARTING_STOCK = {RICE: 2 * sum(WORKER_COUNTS) + 2, DAL: 4 * sum(WORKER_COUNTS) + 4, LAST_UNIT: 1}


def literal(value):
    return "'" + value.replace("'", "''") + "'"


@dataclass(frozen=True)
class Basket:
    number: int
    items: dict
    outcome: str

    @property
    def customer(self):
        return f"49000000-0000-4000-8000-{self.number:012d}"

    @property
    def request(self):
        return f"49100000-0000-4000-8000-{self.number:012d}"

    @property
    def address(self):
        return f"Synthetic checkout address {self.number}"

    @property
    def amount(self):
        return sum(PRICES[product] * quantity for product, quantity in self.items.items())

    @property
    def provider_order(self):
        return f"order_LocalConcurrency{self.number}"

    @property
    def provider_payment(self):
        return f"pay_LocalConcurrency{self.number}"


class Session:
    """One psql process keeps a real PostgreSQL session open across committed RPCs."""

    END = b"zooget_checkout_command_complete\n"

    def __init__(self, cluster):
        self.cluster = cluster
        self.samples = []

    def __enter__(self):
        self.errors = TemporaryFile()
        try:
            self.process = subprocess.Popen(
                [str(self.cluster.binaries / "psql"), "-XqAt", *self.cluster.options,
                 "--dbname", DATABASE, "-v", "ON_ERROR_STOP=1"],
                env=self.cluster.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errors,
            )
            self.pid = self.query("select pg_backend_pid();")
        except BaseException:
            if hasattr(self, "process"):
                self.close()
            else:
                self.errors.close()
            raise
        return self

    def query(self, sql):
        self.process.stdin.write((sql + "\n\\echo " + self.END.decode()).encode())
        self.process.stdin.flush()
        deadline = monotonic() + 35
        output = bytearray()
        while not output.endswith(self.END):
            ready, _, _ = select.select([self.process.stdout], [], [], max(0, deadline - monotonic()))
            require(ready, "Timed out waiting for a local checkout database response")
            chunk = os.read(self.process.stdout.fileno(), 16384)
            if not chunk:
                self.errors.seek(0)
                detail = self.errors.read(4096).decode(errors="replace").strip()
                raise RuntimeError(f"Local checkout SQL failed: {detail}")
            output.extend(chunk)
        result = output[:-len(self.END)].strip()
        require(result, "Checkout SQL returned no result")
        return json.loads(result)

    def call(self, step, sql, *, customer=None):
        if customer is None:
            identity = "set local role service_role;"
        else:
            identity = f"set local role authenticated; set local request.jwt.claim.sub = '{customer}';"
        start = monotonic()
        result = self.query(f"begin isolation level read committed; {identity}\nselect {sql};\ncommit;")
        self.samples.append((step, 1000 * (monotonic() - start)))
        return result

    def close(self):
        try:
            self.process.stdin.close()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        finally:
            self.process.stdout.close()
            self.errors.close()

    def __exit__(self, *_):
        self.close()


def parallel(cluster, tasks):
    start = Barrier(len(tasks), timeout=10)

    def run(session, task):
        start.wait()
        return task(session)

    with ExitStack() as stack:
        sessions = [stack.enter_context(Session(cluster)) for _ in tasks]
        require(len({session.pid for session in sessions}) == len(tasks), "Expected independent database sessions")
        with ThreadPoolExecutor(max_workers=len(tasks)) as workers:
            futures = [workers.submit(run, session, task) for session, task in zip(sessions, tasks)]
            return [future.result() for future in futures], [sample for session in sessions for sample in session.samples]


def reserve(session, basket, *, replay=False, contention=False):
    items = literal(json.dumps([{"product_id": product, "quantity": quantity} for product, quantity in basket.items.items()]))
    args = f"{items}::jsonb, '{basket.request}', {literal(basket.address)}"
    if contention:
        return session.call("reserve", f"zooget_rehearsal.try_last_unit({args})", customer=basket.customer)
    return session.call(
        "reserveReplay" if replay else "reserve",
        f"to_jsonb(r) from public.reserve_checkout_v2(9.5, 78.5, {args}, 'Synthetic landmark') r",
        customer=basket.customer,
    )


def release(session, basket, hold, *, replay=False):
    reservation = hold["reservation_id"]
    result = session.call(
        "releaseReplay" if replay else "release", f"to_jsonb(public.release_checkout_v1('{reservation}'))",
        customer=basket.customer,
    )
    require(result is True, "The shopper could not release their hold")


def bind(session, basket, hold):
    reservation = hold["reservation_id"]
    prepared = session.call("prepare", f"to_jsonb(p) from public.staging_razorpay_checkout_attempt_v1("
                            f"'{basket.customer}', '{reservation}', true) p")
    require(prepared["status"] == "pending" and prepared["amount_paise"] == basket.amount
            and prepared["provider_order_id"] is None, "Unexpected staging payment preparation result")
    bound = session.call("bind", f"to_jsonb(p) from public.bind_checkout_payment_v1("
                         f"'{basket.customer}', '{reservation}', '{basket.provider_order}', {basket.amount}, 'INR') p")
    require(bound["status"] == "pending" and bound["provider_order_id"] == basket.provider_order,
            "The staging payment did not bind to its original provider order")


def capture(session, basket, hold, *, replay=False):
    result = session.call("captureReplay" if replay else "capture", f"to_jsonb(p) from "
                          f"public.record_staging_razorpay_capture_v1('{basket.provider_order}', "
                          f"'{basket.provider_payment}', {basket.amount}, 'INR') p")
    require(result["reservation_id"] == hold["reservation_id"] and result["amount_paise"] == basket.amount
            and result["status"] == basket.outcome and bool(result["order_id"]) == (basket.outcome == "confirmed"),
            "The synthetic capture did not reach its expected staging state")
    return result


def mixed_workflow(baskets):
    def run(session):
        completed = []
        for basket in baskets:
            hold = reserve(session, basket)
            require(reserve(session, basket, replay=True) == hold, "The hold replay changed the reservation")
            order = None
            if basket.outcome == "released":
                release(session, basket, hold)
                release(session, basket, hold, replay=True)
            else:
                bind(session, basket, hold)
                captured = capture(session, basket, hold)
                require(capture(session, basket, hold, replay=True) == captured, "The capture replay changed the result")
                order = captured["order_id"]
            completed.append((basket, hold, order))
        return completed
    return run


def summarize(samples):
    steps = {}
    for step, duration in samples:
        steps.setdefault(step, []).append(duration)
    return {step: {"samples": len(durations), "p95Ms": round(sorted(durations)[ceil(0.95 * len(durations)) - 1], 3)}
            for step, durations in steps.items()}


def reconcile(cluster, completed):
    stock = STARTING_STOCK.copy()
    reservations = {}
    payments = orders = refunds = 0
    for basket, hold, order in completed:
        confirmed = basket.outcome == "confirmed"
        paid = basket.outcome != "released"
        payments += paid
        orders += confirmed
        refunds += basket.outcome == "refund_required"
        if confirmed:
            for product, quantity in basket.items.items():
                stock[product] -= quantity
        reservations[basket.request] = {
            "reservationId": hold["reservation_id"], "customer": basket.customer, "amountPaise": basket.amount,
            "address": basket.address, "landmark": "Synthetic landmark", "coordinates": [9.5, 78.5],
            "closed": True, "items": basket.items,
            "itemSnapshots": {product: [quantity, PRICES[product]] for product, quantity in basket.items.items()},
            "providerOrder": basket.provider_order if paid else None, "paymentAmount": basket.amount if paid else None,
            "paymentCurrency": "INR" if paid else None, "testPayment": True if paid else None,
            "providerPayment": basket.provider_payment if paid else None, "captureAmount": basket.amount if paid else None,
            "captureCurrency": "INR" if paid else None, "captureDisposition": basket.outcome if paid else None,
            "orderId": order, "orderAmount": basket.amount if confirmed else None, "orderItemsMatch": True if confirmed else None,
        }

    expected_counts = {"reservations": len(completed), "addresses": len(completed),
                       "reservationItems": sum(len(basket.items) for basket, _, _ in completed),
                       "openReservations": 0, "payments": payments, "captures": payments,
                       "orders": orders, "refundReviews": refunds}
    ledger = json.loads(cluster.query(DATABASE, (HERE / "checkout-concurrency-ledger.sql").read_text()))
    require(ledger["counts"] == expected_counts, f"Ledger counts differ: expected {expected_counts}, found {ledger['counts']}")
    require(ledger["stock"] == stock, f"Stock differs: expected {stock}, found {ledger['stock']}")
    require(ledger["reservations"].keys() == reservations.keys(), "The ledger contains unexpected reservation requests")
    for request, expected in reservations.items():
        actual = ledger["reservations"][request]
        different = [field for field in expected if actual.get(field) != expected[field]]
        require(not different, f"Reservation {request} differs in {', '.join(different)}")
    return {**expected_counts, "stockRemaining": {"rice": stock[RICE], "dal": stock[DAL], "lastUnit": stock[LAST_UNIT]}}


def rehearse(cluster):
    cohorts = {}
    next_number = 1
    for workers in WORKER_COUNTS:
        cohort = []
        for index in range(workers):
            outcomes = ("released", "confirmed") if index % 2 == 0 else ("confirmed", "released")
            cohort.append(tuple(Basket(next_number + offset, MIXED_ITEMS, outcome) for offset, outcome in enumerate(outcomes)))
            next_number += 2
        cohorts[workers] = cohort
    contenders = [Basket(number, {LAST_UNIT: 1}, "released") for number in range(101, 109)]
    duplicate = Basket(201, MIXED_ITEMS, "confirmed")
    late = Basket(202, MIXED_ITEMS, "refund_required")
    baskets = [basket for cohort in cohorts.values() for pair in cohort for basket in pair] + contenders + [duplicate, late]

    fresh = cluster.query(RECOVERY.SEED, f"""
        select not exists (select 1 from pg_database where datname = '{DATABASE}')
          and not exists (select 1 from zooget_private.products)
          and not exists (select 1 from zooget_private.hub_catalog)
          and not exists (select 1 from zooget_private.service_zones)
          and not exists (select 1 from zooget_private.checkout_reservations)
          and not exists (select 1 from zooget_private.hubs where checkout_enabled);
        """)
    require(fresh == "t", "Use an empty staging fixture with no existing checkout rehearsal database")
    cluster.create(DATABASE, RECOVERY.SEED)
    seed_sql = (HERE / "checkout-concurrency-seed.sql").read_text()
    seed_sql = seed_sql.replace("/* test customers */", ", ".join(f"('{basket.customer}')" for basket in baskets))
    seed_sql = seed_sql.replace("/* test stock */", ", ".join(f"('{product}', {PRICES[product]}, {units})" for product, units in STARTING_STOCK.items()))
    cluster.query(DATABASE, seed_sql)

    runs = []
    completed = []
    for workers, cohort in cohorts.items():
        results, samples = parallel(cluster, [mixed_workflow(pair) for pair in cohort])
        completed.extend(result for pair in results for result in pair)
        runs.append({"sessions": workers, "baskets": 2 * workers, "timing": summarize(samples)})
        reconcile(cluster, completed)

    holds, samples = parallel(cluster, [lambda session, basket=basket: reserve(session, basket, contention=True)
                                        for basket in contenders])
    winners = [(basket, hold) for basket, hold in zip(contenders, holds) if hold is not None]
    require(len(winners) == 1, "Exactly one shopper must reserve the last unit")
    winner, hold = winners[0]
    with Session(cluster) as session:
        release(session, winner, hold)
        samples += session.samples
    completed.append((winner, hold, None))
    reconcile(cluster, completed)
    contention = {"sessions": len(contenders), "winners": len(winners), "stockUnavailable": holds.count(None),
                  "timing": summarize(samples)}

    holds, samples = parallel(cluster, [lambda session: reserve(session, duplicate)] * 8)
    require(all(hold == holds[0] for hold in holds), "Concurrent retries produced different holds")
    hold = holds[0]
    with Session(cluster) as session:
        bind(session, duplicate, hold)
        samples += session.samples
    captures, capture_samples = parallel(cluster, [lambda session: capture(session, duplicate, hold)] * 8)
    require(all(result == captures[0] for result in captures), "Concurrent capture retries produced different orders")
    completed.append((duplicate, hold, captures[0]["order_id"]))
    reconcile(cluster, completed)
    duplicates = {"sessions": len(holds), "distinctHolds": 1, "distinctOrders": 1,
                  "timing": summarize(samples + capture_samples)}

    with Session(cluster) as session:
        hold = reserve(session, late)
        bind(session, late, hold)
        release(session, late, hold)
        captured = capture(session, late, hold)
        require(capture(session, late, hold, replay=True) == captured, "The late capture replay changed the refund review")
        completed.append((late, hold, None))
        late_capture = {"status": captured["status"], "timing": summarize(session.samples)}

    return {"scope": "isolated_local_synthetic_staging_checkout", "database": DATABASE,
            "timingScope": "local psql round trip through committed transaction", "runs": runs,
            "lastUnit": contention, "duplicateRequest": duplicates, "releasedHoldCapture": late_capture,
            "ledger": reconcile(cluster, completed)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-bin", type=Path, required=True)
    parser.add_argument("--socket-dir", type=Path, required=True)
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args()
    os.umask(0o077)
    cluster = RECOVERY.Cluster(args.pg_bin, args.socket_dir, args.port)
    cluster.check_seed()
    print(json.dumps(rehearse(cluster), indent=2))


if __name__ == "__main__":
    main()
