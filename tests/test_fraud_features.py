import sys
from pathlib import Path

import pytest

sys.path.append(str(Path(__file__).resolve().parents[1] / "databricks" / "src"))

pyspark = pytest.importorskip("pyspark")

from pyspark.sql import SparkSession  # noqa: E402
from pyspark.sql import functions as F  # noqa: E402

from transformations.fraud_features import (  # noqa: E402
    add_amount_deviation_feature,
    add_currency_diversity_feature,
    add_device_reuse_feature,
    add_first_time_merchant_feature,
    add_geo_velocity_feature,
    add_ip_reuse_feature,
    add_merchant_category_diversity_feature,
    add_merchant_risk_score,
    add_new_device_for_account_feature,
    add_night_transaction_feature,
    add_round_amount_feature,
    add_transaction_velocity_features,
)


@pytest.fixture(scope="module")
def spark():
    return SparkSession.builder.master("local[2]").appName("test-fraud-features").getOrCreate()


def test_geo_velocity_flags_impossible_travel(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 10:00:00", "US"),
            ("a1", "t2", "2024-01-01 10:05:00", "FR"),  # 5 min later, different country
        ],
        ["account_id", "transaction_id", "transaction_ts", "country_code"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_geo_velocity_feature(df).collect()}
    assert out["t2"]["is_impossible_travel"] is True
    assert out["t1"]["is_impossible_travel"] is False


def test_device_reuse_counts_distinct_accounts(spark):
    df = spark.createDataFrame(
        [
            ("d1", "a1", "2024-01-01 00:00:00"),
            ("d1", "a2", "2024-01-01 01:00:00"),
            ("d1", "a3", "2024-01-01 02:00:00"),
        ],
        ["device_id", "account_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = add_device_reuse_feature(df).orderBy("transaction_ts").collect()
    assert out[-1]["distinct_accounts_per_device_24h"] >= 2


def test_ip_reuse_counts_distinct_accounts(spark):
    df = spark.createDataFrame(
        [
            ("203.0.113.5", "a1", "2024-01-01 00:00:00"),
            ("203.0.113.5", "a2", "2024-01-01 01:00:00"),
            ("203.0.113.5", "a3", "2024-01-01 02:00:00"),
        ],
        ["ip_address", "account_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = add_ip_reuse_feature(df).orderBy("transaction_ts").collect()
    assert out[-1]["distinct_accounts_per_ip_24h"] >= 2


def test_ip_reuse_does_not_flag_single_account_on_its_own_ip(spark):
    df = spark.createDataFrame(
        [
            ("203.0.113.5", "a1", "2024-01-01 00:00:00"),
            ("203.0.113.5", "a1", "2024-01-01 01:00:00"),
        ],
        ["ip_address", "account_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = add_ip_reuse_feature(df).orderBy("transaction_ts").collect()
    assert out[-1]["distinct_accounts_per_ip_24h"] == 1


def test_merchant_risk_score_fills_default_when_missing(spark):
    txns = spark.createDataFrame([("m_unknown",)], ["merchant_category"])
    lookup = spark.createDataFrame([("m_known", 0.9)], ["merchant_category", "merchant_risk_score"])

    out = add_merchant_risk_score(txns, lookup).collect()[0]
    assert out["merchant_risk_score"] == 0.5


def test_amount_deviation_flags_outlier_for_account_history(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", 20.0),
            ("a1", "t2", "2024-01-02 00:00:00", 25.0),
            ("a1", "t3", "2024-01-03 00:00:00", 22.0),
            ("a1", "t4", "2024-01-04 00:00:00", 2000.0),  # wildly out of character for a1
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_amount_deviation_feature(df).collect()}
    assert out["t4"]["is_amount_outlier"] is True
    assert out["t1"]["is_amount_outlier"] is False
    assert out["t2"]["is_amount_outlier"] is False


def test_amount_deviation_does_not_flag_first_transaction(spark):
    # Only one prior observation in the window -> stddev is null/zero, not an outlier by default.
    df = spark.createDataFrame(
        [("a1", "t1", "2024-01-01 00:00:00", 500.0)],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = add_amount_deviation_feature(df).collect()[0]
    assert out["is_amount_outlier"] is False


def test_first_time_merchant_flags_only_the_first_account_merchant_pairing(spark):
    df = spark.createDataFrame(
        [
            ("a1", "m1", "t1", "2024-01-01 00:00:00"),
            ("a1", "m1", "t2", "2024-01-02 00:00:00"),  # 2nd txn, same account+merchant
            ("a1", "m2", "t3", "2024-01-03 00:00:00"),  # different merchant -> first again
        ],
        ["account_id", "merchant_id", "transaction_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_first_time_merchant_feature(df).collect()}
    assert out["t1"]["is_first_time_merchant"] is True
    assert out["t2"]["is_first_time_merchant"] is False
    assert out["t3"]["is_first_time_merchant"] is True


def test_first_time_merchant_tracks_separate_accounts_independently(spark):
    df = spark.createDataFrame(
        [
            ("a1", "m1", "t1", "2024-01-01 00:00:00"),
            ("a2", "m1", "t2", "2024-01-01 00:00:00"),  # same merchant, different account
        ],
        ["account_id", "merchant_id", "transaction_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_first_time_merchant_feature(df).collect()}
    assert out["t1"]["is_first_time_merchant"] is True
    assert out["t2"]["is_first_time_merchant"] is True


def test_new_device_flags_only_the_first_account_device_pairing(spark):
    df = spark.createDataFrame(
        [
            ("a1", "d1", "t1", "2024-01-01 00:00:00"),
            ("a1", "d1", "t2", "2024-01-02 00:00:00"),  # 2nd txn, same account+device
            ("a1", "d2", "t3", "2024-01-03 00:00:00"),  # different device -> new again
        ],
        ["account_id", "device_id", "transaction_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_new_device_for_account_feature(df).collect()}
    assert out["t1"]["is_new_device_for_account"] is True
    assert out["t2"]["is_new_device_for_account"] is False
    assert out["t3"]["is_new_device_for_account"] is True


def test_new_device_tracks_separate_accounts_independently(spark):
    df = spark.createDataFrame(
        [
            ("a1", "d1", "t1", "2024-01-01 00:00:00"),
            ("a2", "d1", "t2", "2024-01-01 00:00:00"),  # same device, different account
        ],
        ["account_id", "device_id", "transaction_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_new_device_for_account_feature(df).collect()}
    assert out["t1"]["is_new_device_for_account"] is True
    assert out["t2"]["is_new_device_for_account"] is True


def test_new_device_leaves_null_device_rows_unflagged(spark):
    df = spark.createDataFrame(
        [
            ("a1", None, "t1", "2024-01-01 00:00:00"),  # card-present txn, no device_id
        ],
        ["account_id", "device_id", "transaction_id", "transaction_ts"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_new_device_for_account_feature(df).collect()}
    assert out["t1"]["is_new_device_for_account"] is False
    assert out["t1"]["account_device_txn_seq"] is None


def test_round_amount_flags_round_dollar_values(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", 100.00),
            ("a1", "t2", "2024-01-01 01:00:00", 42.17),
            ("a1", "t3", "2024-01-01 02:00:00", 500.00),
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_round_amount_feature(df).collect()}
    assert out["t1"]["is_round_amount"] is True
    assert out["t2"]["is_round_amount"] is False
    assert out["t3"]["is_round_amount"] is True


def test_round_amount_rate_reflects_trailing_window(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", 100.00),
            ("a1", "t2", "2024-01-01 01:00:00", 200.00),
            ("a1", "t3", "2024-01-01 02:00:00", 17.42),
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_round_amount_feature(df).collect()}
    # By t3, 2 of the 3 trailing-window transactions were round amounts.
    assert abs(out["t3"]["round_amount_rate_7d"] - (2 / 3)) < 1e-9


def test_night_transaction_flags_overnight_hour(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 02:30:00", 25.00),
            ("a1", "t2", "2024-01-01 14:00:00", 25.00),
            ("a1", "t3", "2024-01-01 05:00:00", 25.00),
            ("a1", "t4", "2024-01-01 06:00:00", 25.00),
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_night_transaction_feature(df).collect()}
    assert out["t1"]["is_night_transaction"] is True
    assert out["t2"]["is_night_transaction"] is False
    # NIGHT_HOUR_END (5) is inclusive.
    assert out["t3"]["is_night_transaction"] is True
    assert out["t4"]["is_night_transaction"] is False


def test_night_transaction_rate_reflects_trailing_window(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 02:00:00", 25.00),
            ("a1", "t2", "2024-01-01 03:00:00", 25.00),
            ("a1", "t3", "2024-01-01 14:00:00", 25.00),
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_night_transaction_feature(df).collect()}
    # By t3, 2 of the 3 trailing-window transactions were overnight.
    assert abs(out["t3"]["night_transaction_rate_7d"] - (2 / 3)) < 1e-9


def test_transaction_velocity_counts_and_sums_trailing_1h_window(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 10:00:00", 10.0),
            ("a1", "t2", "2024-01-01 10:30:00", 20.0),  # 30 min after t1 -> inside 1h window
            ("a1", "t3", "2024-01-01 12:00:00", 30.0),  # 90 min after t1 -> outside 1h window
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_transaction_velocity_features(df).collect()}
    assert out["t2"]["txn_count_1h"] == 2
    assert out["t2"]["txn_amount_sum_1h"] == 30.0
    # t3 only sees itself in the trailing 1h window -- t1/t2 have already aged out.
    assert out["t3"]["txn_count_1h"] == 1
    assert out["t3"]["txn_amount_sum_1h"] == 30.0


def test_transaction_velocity_24h_window_is_wider_than_1h(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", 10.0),
            ("a1", "t2", "2024-01-01 12:00:00", 20.0),  # 12h after t1 -> outside 1h, inside 24h
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_transaction_velocity_features(df).collect()}
    assert out["t2"]["txn_count_1h"] == 1
    assert out["t2"]["txn_amount_sum_1h"] == 20.0
    assert out["t2"]["txn_count_24h"] == 2
    assert out["t2"]["txn_amount_sum_24h"] == 30.0


def test_transaction_velocity_tracks_separate_accounts_independently(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 10:00:00", 10.0),
            ("a1", "t2", "2024-01-01 10:15:00", 10.0),
            ("a2", "t3", "2024-01-01 10:15:00", 999.0),
        ],
        ["account_id", "transaction_id", "transaction_ts", "amount"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_transaction_velocity_features(df).collect()}
    assert out["t2"]["txn_count_1h"] == 2
    # a2's single transaction must not be inflated by a1's activity in the same window.
    assert out["t3"]["txn_count_1h"] == 1
    assert out["t3"]["txn_amount_sum_1h"] == 999.0

def test_currency_diversity_flags_wide_spread_in_window(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", "USD"),
            ("a1", "t2", "2024-01-01 02:00:00", "EUR"),
            ("a1", "t3", "2024-01-01 04:00:00", "GBP"),  # 3rd distinct currency within 24h
        ],
        ["account_id", "transaction_id", "transaction_ts", "currency"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_currency_diversity_feature(df).collect()}
    assert out["t3"]["distinct_currencies_24h"] == 3
    assert out["t3"]["is_multi_currency_24h"] is True
    # Only one currency seen so far at t1 -- not flagged.
    assert out["t1"]["is_multi_currency_24h"] is False


def test_currency_diversity_does_not_flag_single_currency_activity(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", "USD"),
            ("a1", "t2", "2024-01-01 02:00:00", "USD"),
            ("a1", "t3", "2024-01-01 04:00:00", "USD"),
        ],
        ["account_id", "transaction_id", "transaction_ts", "currency"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {row["transaction_id"]: row for row in add_currency_diversity_feature(df).collect()}
    assert out["t3"]["distinct_currencies_24h"] == 1
    assert out["t3"]["is_multi_currency_24h"] is False

def test_merchant_category_diversity_flags_wide_spread_in_window(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", "grocery"),
            ("a1", "t2", "2024-01-01 01:00:00", "gas"),
            ("a1", "t3", "2024-01-01 02:00:00", "electronics"),
            ("a1", "t4", "2024-01-01 03:00:00", "jewelry"),
            ("a1", "t5", "2024-01-01 04:00:00", "wire_transfer"),  # 5th distinct category within 24h
        ],
        ["account_id", "transaction_id", "transaction_ts", "merchant_category"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {
        row["transaction_id"]: row
        for row in add_merchant_category_diversity_feature(df).collect()
    }
    assert out["t5"]["distinct_merchant_categories_24h"] == 5
    assert out["t5"]["is_wide_merchant_category_spread_24h"] is True
    # Only one category seen so far at t1 -- not flagged.
    assert out["t1"]["is_wide_merchant_category_spread_24h"] is False


def test_merchant_category_diversity_does_not_flag_routine_spread(spark):
    df = spark.createDataFrame(
        [
            ("a1", "t1", "2024-01-01 00:00:00", "grocery"),
            ("a1", "t2", "2024-01-01 08:00:00", "gas"),
            ("a1", "t3", "2024-01-01 18:00:00", "restaurant"),
        ],
        ["account_id", "transaction_id", "transaction_ts", "merchant_category"],
    ).withColumn("transaction_ts", F.to_timestamp("transaction_ts"))

    out = {
        row["transaction_id"]: row
        for row in add_merchant_category_diversity_feature(df).collect()
    }
    assert out["t3"]["distinct_merchant_categories_24h"] == 3
    assert out["t3"]["is_wide_merchant_category_spread_24h"] is False

