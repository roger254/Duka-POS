"""Subscription limits the Hub enforces (docs/Hub_Required_Plan.md, phase A)."""

# ruff: noqa: F811 - `hub` is the pytest fixture imported from test_sync

from datetime import UTC, datetime, timedelta

import pytest

from app import billing
from tests.test_sync import hub, new_uuid, push, rec  # noqa: F401

LONG_AGO = "2020-01-01T00:00:00.000Z"


def iso_ms(dt: datetime) -> str:
    """How the app sends times: Dart's toIso8601String() in UTC."""
    return dt.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%S.123Z")


def shop_id(hub) -> int:
    return hub["till"]["shop_id"]


def expire(hub, days_ago: int = 30) -> datetime:
    """Moves the shop's paid-until into the past. Returns the new grace_until."""
    paid = billing.now_utc() - timedelta(days=days_ago)
    hub["conn"].execute(
        "UPDATE subscriptions SET paid_until = ? WHERE shop_id = ?",
        (billing.iso(paid), shop_id(hub)),
    )
    return paid + timedelta(days=7)


# ---------------------------------------------------------------- products


def test_trial_products_stop_at_the_limit(hub):
    billing.set_setting(hub["conn"], "trial_max_products", 2)
    a, b, c = new_uuid(), new_uuid(), new_uuid()
    r = push(
        hub,
        "till",
        rec("products", a, name="A", active=True),
        rec("products", b, name="B", active=True),
        rec("products", c, name="C", active=True),
    ).json()
    assert r["accepted"] == 2
    assert r["rejected"] == [{"entity": "products", "uuid": c, "reason": "product_limit"}]
    # Editing a product already on the Hub is fine.
    assert push(hub, "phone", rec("products", a, name="A2", active=True)).json()["accepted"] == 1
    # Switching one off makes room for the refused one, and its refusal is forgotten.
    push(hub, "till", rec("products", b, name="B", active=False))
    assert push(hub, "till", rec("products", c, name="C", active=True)).json()["accepted"] == 1
    left = hub["conn"].execute("SELECT COUNT(*) FROM sync_rejections").fetchone()[0]
    assert left == 0
    # Switching the other back on would be a third active product.
    r = push(hub, "till", rec("products", b, name="B", active=True)).json()
    assert r["rejected"][0]["reason"] == "product_limit"


def test_paid_plans_have_no_product_limit(hub):
    billing.set_setting(hub["conn"], "trial_max_products", 1)
    billing.extend(hub["conn"], shop_id(hub), source="admin", reference="t", plan_code="monthly")
    records = [rec("products", new_uuid(), name=f"P{i}", active=True) for i in range(5)]
    assert push(hub, "till", *records).json()["accepted"] == 5


def test_the_licence_carries_the_product_limit():
    signer = billing.LicenceSigner(billing.new_licence_keypair()[0])
    token = signer.sign({**_status(on_trial=True), "max_products": 100})
    payload = billing.verify_licence(token, signer.public_key_b64())
    assert payload["max_products"] == 100 and payload["v"] == 1


def _status(on_trial: bool) -> dict:
    return {
        "shop_id": 1,
        "status": "trial" if on_trial else "active",
        "plan": None,
        "paid_until": "2027-01-01T00:00:00Z",
        "grace_until": "2027-01-08T00:00:00Z",
        "max_devices": 3,
    }


# ---------------------------------------------------------------- read-only shops


def test_sales_made_after_the_shop_went_read_only_are_refused(hub):
    grace_until = expire(hub)
    before, after = new_uuid(), new_uuid()
    made_before = iso_ms(grace_until - timedelta(hours=1))
    made_after = iso_ms(grace_until + timedelta(hours=1))
    r = push(
        hub,
        "till",
        rec("sales", before, status="paid", total_cents=500, created_at=made_before),
        rec("sales", after, status="paid", total_cents=900, created_at=made_after),
        rec("sale_lines", new_uuid(), sale_uuid=after, line_total_cents=900),
        rec("payments", new_uuid(), sale_uuid=after, amount_cents=900),
        rec("sale_lines", new_uuid(), sale_uuid=before, line_total_cents=500),
    ).json()
    # An offline sale made while the shop could still sell gets through.
    assert r["accepted"] == 2
    assert [x["reason"] for x in r["rejected"]] == ["read_only", "sale_refused", "sale_refused"]
    # A later batch with more of the refused sale is refused too.
    late = push(hub, "phone", rec("stock_ledger", new_uuid(), sale_uuid=after)).json()
    assert late["rejected"][0]["reason"] == "sale_refused"
    # A sale with no time counts as made now.
    r = push(hub, "till", rec("sales", new_uuid(), status="paid", total_cents=1)).json()
    assert r["rejected"][0]["reason"] == "read_only"


def test_a_sale_already_on_the_hub_can_still_be_cancelled(hub):
    sale = new_uuid()
    push(hub, "till", rec("sales", sale, status="paid", created_at=LONG_AGO))
    expire(hub)
    r = push(hub, "till", rec("sales", sale, status="cancelled", created_at=LONG_AGO)).json()
    assert r["accepted"] == 1


def test_suspended_shops_refuse_sales_made_after_the_suspension(hub):
    billing.set_suspended(hub["conn"], shop_id(hub), True)
    r = push(
        hub,
        "till",
        rec("sales", new_uuid(), status="paid", created_at=LONG_AGO),
        rec("sales", new_uuid(), status="paid", created_at=iso_ms(datetime.now(UTC))),
    ).json()
    assert r["accepted"] == 1 and r["rejected"][0]["reason"] == "read_only"


def test_mpesa_prompts_stop_when_read_only(hub):
    expire(hub)
    r = hub["client"].post(
        "/v1/payments/stk",
        json={"sale_ref": "S1", "amount": 100, "phone": "254708374149"},
        headers=hub["api"],
    )
    assert r.status_code == 402
    assert "Renew" in r.json()["detail"]


# ---------------------------------------------------------------- devices


def invite(hub) -> object:
    return hub["client"].post(
        "/v1/invites", json={"staff_name": "Achieng", "device_type": "till"}, headers=hub["api"]
    )


def test_the_trial_allows_three_devices(hub):
    # The fixture's shop has 2 (its till and a phone). One more fits.
    code = invite(hub).json()["code"]
    third = hub["client"].post("/v1/invites/redeem", json={"code": code, "device_name": "T2"})
    assert third.status_code == 201, third.text
    r = invite(hub)
    assert r.status_code == 403
    assert "allows 3 devices" in r.json()["detail"]
    # Revoking one makes room again.
    hub["client"].post(f"/v1/devices/{third.json()['device_id']}/revoke", headers=hub["api"])
    assert invite(hub).status_code == 201


def test_a_code_made_before_the_limit_was_reached_still_cannot_go_over(hub):
    first, second = invite(hub).json()["code"], invite(hub).json()["code"]
    ok = hub["client"].post("/v1/invites/redeem", json={"code": first, "device_name": "A"})
    assert ok.status_code == 201
    over = hub["client"].post("/v1/invites/redeem", json={"code": second, "device_name": "B"})
    assert over.status_code == 403


def test_plans_set_their_own_device_limit(hub):
    hub["conn"].execute("UPDATE plans SET max_devices = 5 WHERE code = 'monthly'")
    billing.extend(hub["conn"], shop_id(hub), source="admin", reference="t", plan_code="monthly")
    for name in ("A", "B", "C"):
        code = invite(hub).json()["code"]
        r = hub["client"].post("/v1/invites/redeem", json={"code": code, "device_name": name})
        assert r.status_code == 201
    assert invite(hub).status_code == 403


# ---------------------------------------------------------------- admin sets the subscription


def test_admin_can_set_plan_and_date_and_it_is_in_the_ledger(hub):
    conn, sid = hub["conn"], shop_id(hub)
    end = datetime(2027, 3, 31, 20, 59, 59, tzinfo=UTC)
    st = billing.set_subscription(conn, sid, plan_code="yearly", paid_until=end, note="deal")
    assert st["plan"] == "yearly" and st["on_trial"] is False and st["max_products"] is None
    assert st["paid_until"] == "2027-03-31T20:59:59Z"
    # It can also shorten, and put the shop back on trial.
    st = billing.set_subscription(conn, sid, plan_code=None, paid_until=end - timedelta(days=60))
    assert st["on_trial"] is True and st["max_products"] == 100
    notes = [
        r["note"]
        for r in conn.execute(
            "SELECT note FROM subscription_payments WHERE shop_id = ? ORDER BY id", (sid,)
        )
    ]
    assert notes[0] == "set to Yearly until 2027-03-31T20:59:59Z. deal"
    assert notes[1].startswith("set to trial until 2027-01-30")


def test_unknown_plan_is_refused(hub):
    with pytest.raises(billing.BillingError):
        billing.set_subscription(
            hub["conn"], shop_id(hub), plan_code="nope", paid_until=billing.now_utc()
        )
