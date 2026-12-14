import { strict as assert } from "node:assert";
import { test } from "node:test";
import {
  decodePilotOperationsScorecard, defaultPilotOperationsDateRange, isPilotOperationsDateRangeValid,
  pilotOperationsDateToday
} from "@zooget/core/pilot-operations-scorecard";

const range = { startDate: "2026-12-13", endDate: "2026-12-14" };
const revision = "7c44a26e-2c65-4dfa-abb4-def569a9250b";
const emptyDelivery = {
  accepted: 0, on_time: 0, late: 0, cancelled: 0, open_overdue: 0,
  open_within_window: 0, unverified: 0, on_time_basis_points: null as number | null
};

function fixture() {
  const delivery = {
    ...emptyDelivery, accepted: 3, on_time: 1, cancelled: 1, open_within_window: 1, on_time_basis_points: 3333
  };
  return {
    observed_at: "2026-12-13T18:35:00.998235+00:00",
    time_zone: "Asia/Kolkata", start_date: range.startDate, end_date: range.endDate, deadline_minutes: 20,
    approval: {
      hub_enabled: true, checkout_enabled: true, intake_enabled: true, zone_enabled: true,
      schedule_enforced: true, approved_zone_revision: revision, current_zone_revision: revision,
      approved_window_revision: revision, current_window_revision: revision, ready: true
    },
    capacity: {
      window_id: revision, starts_at: "2026-12-13T18:30:00+00:00", ends_at: "2026-12-13T19:30:00+00:00",
      order_limit: 8, accepted: 3, held: 2, remaining: 3
    },
    delivery, days: [
      { service_date: range.startDate, ...emptyDelivery },
      { service_date: range.endDate, ...delivery }
    ],
    evidence: { order_activity_days: 1, ordered_units: 5, picked_units_with_lot_evidence: 2 },
    finance: {
      confirmed_captures: 3, confirmed_capture_paise: 30890, additional_captures: 1,
      refund_required_captures: 1, refund_required_capture_paise: 9025,
      processed_refunds: 1, processed_refund_paise: 9025, bank_match_verified: false
    },
    overdue_orders: [{ order_reference: "2AA7B1D2", status: "picking", deadline_at: "2026-12-13T18:11:00Z" }],
    exceptions: {
      unmatched_captures: 2, conflicting_captures: 0, late_capture_refunds: 1, stock_holds: 0,
      recall_holds: 1, unverified_handoffs: 0, missing_payment_evidence: 1, open_overdue: 1
    }
  };
}

test("pilot dates use the IST calendar across the UTC afternoon and month boundary", () => {
  assert.equal(pilotOperationsDateToday(new Date("2027-02-28T18:29:59Z")), "2027-02-28");
  assert.equal(pilotOperationsDateToday(new Date("2027-02-28T18:30:00Z")), "2027-03-01");
  assert.deepEqual(defaultPilotOperationsDateRange(new Date("2028-02-29T18:30:00Z")), {
    startDate: "2028-02-17", endDate: "2028-03-01"
  });
  const today = "2028-03-01";
  assert.ok(isPilotOperationsDateRangeValid({ startDate: "2028-01-31", endDate: today }, today));
  assert.ok(isPilotOperationsDateRangeValid({ startDate: "2028-02-29", endDate: "2028-02-29" }, today));
  for (const startDate of ["2028-01-30", "2028-02-30", "2028-2-29", "2028-03-02", "0000-03-01"]) {
    assert.equal(isPilotOperationsDateRangeValid({ startDate, endDate: today }, today), false);
  }
  assert.equal(isPilotOperationsDateRangeValid({ startDate: today, endDate: "2028-03-02" }, today), false);
});

test("decodes paid evidence while retaining empty days, under-way orders and exact rupee amounts", () => {
  const payload = fixture();
  const report = decodePilotOperationsScorecard(payload, range);
  assert.equal(report.delivery.accepted, 3);
  assert.equal(report.delivery.openWithinWindow, 1);
  assert.equal(report.delivery.onTimeBasisPoints, 3333);
  assert.equal(report.days[0].onTimeBasisPoints, null);
  assert.equal(report.days[1].serviceDate, range.endDate);
  assert.equal(report.approval.ready, true);
  assert.equal(report.capacity?.remaining, 3);
  assert.equal(report.evidence.orderActivityDays, 1);
  assert.equal(report.finance.processedRefundPaise, 9025);
  assert.equal(report.finance.refundRequiredCapturePaise, 9025);
  assert.equal(report.finance.bankMatchVerified, false);
  assert.equal(report.exceptions.missingPaymentEvidence, 1);
  assert.equal(report.overdueOrders[0].orderReference, "2AA7B1D2");
});

test("rejects stale ranges, out-of-order days, implausible totals and mismatched approvals", () => {
  assert.throws(() => decodePilotOperationsScorecard(fixture(), { ...range, endDate: "2026-12-15" }), TypeError);
  const broken: Array<(payload: ReturnType<typeof fixture>) => void> = [
    payload => { payload.observed_at = "2026-12-13T18:29:00Z"; },
    payload => { payload.observed_at = "2026-11-31T18:35:00Z"; },
    payload => { payload.days.reverse(); },
    payload => { payload.days[1].accepted = 2; },
    payload => { payload.delivery.on_time_basis_points = 3334; },
    payload => { payload.days[0].on_time_basis_points = 0; },
    payload => { payload.evidence.order_activity_days = 2; },
    payload => { payload.evidence.picked_units_with_lot_evidence = 6; },
    payload => { payload.approval.current_zone_revision = "ef6d75e1-fdfc-46cb-bfec-fbeb4984316e"; },
    payload => { payload.capacity.remaining = 5; },
    payload => { payload.finance.processed_refund_paise = 0; },
    payload => { payload.finance.confirmed_capture_paise = Number.MAX_SAFE_INTEGER + 1; },
    payload => { payload.exceptions.recall_holds = -1; },
    payload => { payload.overdue_orders[0].status = "delivered"; },
    payload => { payload.overdue_orders[0].deadline_at = "2026-12-13T18:36:00Z"; },
    payload => { payload.overdue_orders[0].order_reference = revision; }
  ];
  for (const change of broken) {
    const payload = fixture();
    change(payload);
    assert.throws(() => decodePilotOperationsScorecard(payload, range), TypeError);
  }
});
