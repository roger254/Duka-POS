"""The app update policy: version comparison and what a device is told."""

import pytest

from app.apppolicy import AppPolicy, AppPolicyError, is_older, parse_version
from app.db import connect, migrate


@pytest.fixture()
def conn():
    c = connect(":memory:")
    migrate(c)
    yield c
    c.close()


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        ("0.2.3", (0, 2, 3)),
        ("0.2.3+7", (0, 2, 3)),
        ("v0.2.3", (0, 2, 3)),
        ("0.2.3-test.4", (0, 2, 3)),
        ("1.0", (1, 0)),
        ("", None),
        ("dev", None),
        (None, None),
    ],
)
def test_parse_version(value, expected):
    assert parse_version(value) == expected


@pytest.mark.parametrize(
    ("current", "minimum", "older"),
    [
        # Numeric, not string: "0.2.10" is newer than "0.2.3" even though "1" < "3".
        ("0.2.3", "0.2.10", True),
        ("0.2.10", "0.2.3", False),
        ("0.2.3", "0.2.3", False),
        ("0.2.3+7", "0.2.3", False),  # the build number does not count
        ("0.2.2", "0.2.3", True),
        ("0.2", "0.2.0", False),  # same version, padded
        ("dev", "0.2.3", False),  # unknown never blocks
        ("0.2.3", "", False),
        ("0.1.9", "1.0.0", True),
    ],
)
def test_is_older(current, minimum, older):
    assert is_older(current, minimum) is older


def test_no_policy_row_means_off_and_nothing_is_enforced(conn):
    assert AppPolicy(conn).get()["mode"] == "off"
    assert AppPolicy(conn).for_version("0.1.0")["update"] == "none"


def test_prompt_mode_flags_an_old_version_and_leaves_a_new_one_alone(conn):
    AppPolicy(conn).set(mode="prompt", min_version="0.2.3", notes="Faster reports")
    policy = AppPolicy(conn)
    assert policy.for_version("0.2.0") == {
        "update": "prompt",
        "min_version": "0.2.3",
        "notes": "Faster reports",
        "download_url": "",
    }
    assert policy.for_version("0.2.3")["update"] == "none"


def test_force_mode_blocks_an_old_version(conn):
    AppPolicy(conn).set(mode="force", min_version="0.2.3")
    assert AppPolicy(conn).for_version("0.2.0")["update"] == "force"
    assert AppPolicy(conn).for_version("0.2.3")["update"] == "none"


def test_setting_the_policy_again_updates_the_single_row(conn):
    policy = AppPolicy(conn)
    policy.set(mode="prompt", min_version="0.2.3")
    policy.set(mode="force", min_version="0.2.4", notes="x")
    assert conn.execute("SELECT COUNT(*) FROM app_policy").fetchone()[0] == 1
    assert policy.get()["mode"] == "force" and policy.get()["min_version"] == "0.2.4"


@pytest.mark.parametrize(
    ("kwargs", "message"),
    [
        ({"mode": "sometimes"}, "mode must be one of"),
        ({"mode": "prompt", "min_version": "latest"}, "min_version must look like"),
        ({"mode": "prompt", "download_url": "ftp://x"}, "download_url must start with"),
        ({"mode": "prompt", "notes": "x" * 2001}, "notes must be at most"),
    ],
)
def test_bad_settings_are_refused(conn, kwargs, message):
    with pytest.raises(AppPolicyError) as e:
        AppPolicy(conn).set(**kwargs)
    assert message in e.value.message
