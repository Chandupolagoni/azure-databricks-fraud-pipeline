"""Silver -> Gold fraud-relevant feature engineering.

Features are designed to be computable in both batch (this module) and, with the same
window logic, a streaming context — a common ask in fraud platforms moving toward
near-real-time scoring.
"""

from pyspark.sql import DataFrame
from pyspark.sql import functions as F
from pyspark.sql.window import Window

# Trailing-window z-score threshold for flagging a single transaction's amount as an
# outlier for its own account (see add_amount_deviation_feature below).
OUTLIER_ZSCORE_THRESHOLD = 3.0

# Local-hour bounds (inclusive) considered "overnight" for add_night_transaction_feature
# below. 1am-5am is a conservative window where genuine cardholder-present activity is at
# its lowest across retail/e-commerce traffic patterns, while still leaving late-evening
# and early-morning commute hours unflagged.
NIGHT_HOUR_START = 1
NIGHT_HOUR_END = 5

# Minimum trailing-24h distinct-currency count flagged by add_currency_diversity_feature
# below. Legitimate single-currency spending is the overwhelming norm; two currencies in a
# day is unremarkable for a traveling or cross-border cardholder, so the threshold is set one
# above that rather than firing on the first sign of any cross-border activity at all.
MULTI_CURRENCY_THRESHOLD = 3

# Minimum trailing-24h distinct-merchant-category count flagged by
# add_merchant_category_diversity_feature below. A handful of categories in a day (grocery,
# gas, a restaurant) is ordinary single-cardholder spending; a sudden spread across many
# unrelated categories in the same window looks more like a stolen card being tested across
# whatever a fraudster can reach next than one person's errands, so the threshold is set
# above typical daily variety rather than firing on the first sign of any spread at all.
MERCHANT_CATEGORY_DIVERSITY_THRESHOLD = 5


def add_transaction_velocity_features(df: DataFrame) -> DataFrame:
    """Count and sum of transactions per account over trailing 1h/24h windows."""
    account_window_1h = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-3600, 0)
    )
    account_window_24h = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-86400, 0)
    )

    return (
        df.withColumn("txn_count_1h", F.count("transaction_id").over(account_window_1h))
        .withColumn("txn_amount_sum_1h", F.sum("amount").over(account_window_1h))
        .withColumn("txn_count_24h", F.count("transaction_id").over(account_window_24h))
        .withColumn("txn_amount_sum_24h", F.sum("amount").over(account_window_24h))
    )


def add_geo_velocity_feature(df: DataFrame) -> DataFrame:
    """Flags an "impossible travel" pattern: country changes faster than plausible."""
    account_window = Window.partitionBy("account_id").orderBy("transaction_ts")

    return (
        df.withColumn("prev_country_code", F.lag("country_code").over(account_window))
        .withColumn("prev_transaction_ts", F.lag("transaction_ts").over(account_window))
        .withColumn(
            "minutes_since_prev_txn",
            (F.col("transaction_ts").cast("long") - F.col("prev_transaction_ts").cast("long")) / 60.0,
        )
        .withColumn(
            "is_country_mismatch",
            (F.col("prev_country_code").isNotNull())
            & (F.col("country_code") != F.col("prev_country_code")),
        )
        .withColumn(
            "is_impossible_travel",
            F.col("is_country_mismatch") & (F.col("minutes_since_prev_txn") < 60),
        )
    )


def add_device_reuse_feature(df: DataFrame) -> DataFrame:
    """Distinct accounts seen on the same device in the trailing 24h — a shared-device signal."""
    device_window = (
        Window.partitionBy("device_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-86400, 0)
    )
    return df.withColumn(
        "distinct_accounts_per_device_24h",
        F.approx_count_distinct("account_id").over(device_window),
    )


def add_ip_reuse_feature(df: DataFrame) -> DataFrame:
    """Distinct accounts seen on the same IP address in the trailing 24h.

    `add_device_reuse_feature` above covers the shared-device case, but `device_id` is
    only populated for channels that actually fingerprint a device (the mobile app, a
    recognized browser) -- `RAW_TRANSACTIONS.ip_address` lands and survives
    `cleansing.py::apply_data_quality_rules` for every channel, including card-present
    swipes and IVR/phone-channel transactions where no device fingerprint exists at all,
    so it's a strictly wider-coverage fallback for the same shared-infrastructure signal
    (a fraud ring working several stolen accounts from one NAT'd IP or VPN exit node).
    Mirrors `add_device_reuse_feature`'s windowing exactly, partitioned on `ip_address`
    instead of `device_id`.
    """
    ip_window = (
        Window.partitionBy("ip_address")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-86400, 0)
    )
    return df.withColumn(
        "distinct_accounts_per_ip_24h",
        F.approx_count_distinct("account_id").over(ip_window),
    )


def add_amount_deviation_feature(df: DataFrame) -> DataFrame:
    """Flags a transaction whose amount is a statistical outlier for its own account.

    The velocity features above (txn_count_*, txn_amount_sum_*) catch unusually *many* or
    unusually *large-in-aggregate* transactions over a window, but say nothing about a single
    transaction's size relative to that specific account's own spending pattern -- a $2,000
    purchase on an account that normally transacts in $20-$50 increments barely moves a 24h
    sum (it's one transaction), yet is exactly the kind of signal those windows miss. This
    computes a trailing 30-day per-account mean/stddev of `amount` and flags any transaction
    more than OUTLIER_ZSCORE_THRESHOLD standard deviations above it. Accounts with fewer than
    two prior transactions in the window (stddev undefined) are left unflagged rather than
    treated as an outlier by default.
    """
    account_window_30d = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-30 * 86400, 0)
    )

    return (
        df.withColumn("account_amount_mean_30d", F.avg("amount").over(account_window_30d))
        .withColumn("account_amount_stddev_30d", F.stddev("amount").over(account_window_30d))
        .withColumn(
            "amount_zscore_30d",
            F.when(
                F.col("account_amount_stddev_30d") > 0,
                (F.col("amount") - F.col("account_amount_mean_30d"))
                / F.col("account_amount_stddev_30d"),
            ).otherwise(F.lit(None).cast("double")),
        )
        .withColumn(
            "is_amount_outlier",
            F.coalesce(F.col("amount_zscore_30d") > OUTLIER_ZSCORE_THRESHOLD, F.lit(False)),
        )
    )


def add_first_time_merchant_feature(df: DataFrame) -> DataFrame:
    """Flags a transaction as the account's first-ever transaction with that merchant.

    On its own this is a weak signal -- every legitimate account-merchant relationship starts
    somewhere -- but it's exactly the missing half of `add_amount_deviation_feature`: a stolen
    card's first real test tends to be a normal-or-larger purchase at a merchant the account
    has never used before, which an amount-outlier flag alone can miss (the amount may not
    clear OUTLIER_ZSCORE_THRESHOLD) and the card-testing view
    (`snowflake/ddl/12_create_card_testing_watchlist.sql`) is tuned for a different pattern
    (many small transactions, not one unfamiliar one). Uses a per-(account_id, merchant_id)
    cumulative count rather than a time-bounded window, so it's correct from the very first
    transaction a pair has ever had, with no bootstrap period needed.
    """
    account_merchant_window = (
        Window.partitionBy("account_id", "merchant_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rowsBetween(Window.unboundedPreceding, Window.currentRow)
    )

    return df.withColumn(
        "account_merchant_txn_seq",
        F.count("transaction_id").over(account_merchant_window),
    ).withColumn(
        "is_first_time_merchant",
        F.col("account_merchant_txn_seq") == 1,
    )


def add_new_device_for_account_feature(df: DataFrame) -> DataFrame:
    """Flags a transaction as the account's first-ever transaction from that device.

    `add_device_reuse_feature` looks at a device from the *device's* perspective (how many
    distinct accounts have used it), which is a strong shared-device/fraud-ring signal but
    says nothing about the far more common account-takeover pattern: a single account
    transacting from a device it has never used before, with no other account involved at
    all -- exactly the moment a stolen credential set gets used on the fraudster's own
    phone/browser for the first time. Shaped like `add_first_time_merchant_feature`'s
    per-(account, X) cumulative count, applied to `device_id` instead of `merchant_id`.
    `device_id` is only populated for the `digital` channel (see data_dictionary.md), so
    `card-present`/`card-not-present`/`atm` rows -- which have no device to be new -- are
    left unflagged rather than counted as "new" against a null device.
    """
    account_device_window = (
        Window.partitionBy("account_id", "device_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rowsBetween(Window.unboundedPreceding, Window.currentRow)
    )

    return df.withColumn(
        "account_device_txn_seq",
        F.when(
            F.col("device_id").isNotNull(),
            F.count("transaction_id").over(account_device_window),
        ),
    ).withColumn(
        "is_new_device_for_account",
        F.coalesce(F.col("account_device_txn_seq") == 1, F.lit(False)),
    )


def add_merchant_risk_score(df: DataFrame, merchant_risk_lookup: DataFrame) -> DataFrame:
    """Joins a precomputed merchant-category risk score (chargeback rate historical avg)."""
    return df.join(merchant_risk_lookup, on="merchant_category", how="left").fillna(
        {"merchant_risk_score": 0.5}
    )


def add_round_amount_feature(df: DataFrame) -> DataFrame:
    """Flags suspiciously round transaction amounts and each account's trailing round-amount rate.

    None of the features above look at the *shape* of the amount itself. `add_amount_deviation_feature`
    catches an amount that's unusually large for the account, but a classic structuring / card-testing
    pattern is the opposite problem: amounts that are perfectly ordinary in size but suspiciously
    round -- exactly $100.00, $500.00, $1,000.00 -- because they were picked by a human or script
    rather than generated by an actual purchase (real retail totals almost always carry cents from
    tax/pricing). A single round amount is weak on its own (plenty of legitimate transfers and bill
    payments are round too), so this also tracks the trailing 7-day *rate* of round amounts per
    account: a sudden run of several round-dollar transactions in a short window is a much stronger
    signal than any one of them individually, and is the pattern this feature is meant to surface.
    """
    account_window_7d = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-7 * 86400, 0)
    )

    return df.withColumn(
        "is_round_amount",
        (F.col("amount") % 1 == 0) & (F.col("amount") % 50 == 0) & (F.col("amount") > 0),
    ).withColumn(
        "round_amount_rate_7d",
        F.avg(F.col("is_round_amount").cast("double")).over(account_window_7d),
    )


def add_night_transaction_feature(df: DataFrame) -> DataFrame:
    """Flags transactions in a low-activity overnight window and each account's trailing rate.

    None of the features above look at *when in the day* a transaction happens. A stolen card
    is frequently tested or drained outside the cardholder's normal waking hours, when a
    legitimate accountholder is unlikely to be transacting and fraud-ops/support staffing is
    thinnest -- but a single overnight transaction is extremely weak on its own (shift workers,
    travelers, and insomniac online shoppers are all real and legitimate). As with
    add_round_amount_feature, the stronger signal is the trailing *rate*: an account that
    normally never transacts overnight suddenly doing so repeatedly in a short window is a much
    better indicator than any one such transaction in isolation.
    """
    account_window_7d = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-7 * 86400, 0)
    )

    return df.withColumn(
        "is_night_transaction",
        F.hour("transaction_ts").between(NIGHT_HOUR_START, NIGHT_HOUR_END),
    ).withColumn(
        "night_transaction_rate_7d",
        F.avg(F.col("is_night_transaction").cast("double")).over(account_window_7d),
    )


def add_currency_diversity_feature(df: DataFrame) -> DataFrame:
    """Flags an account transacting in an unusually wide spread of currencies in a short window.

    `add_geo_velocity_feature` already looks at cross-border activity, but only between two
    *consecutive* transactions -- a pattern that spreads authorizations across several
    currencies in parallel, interleaved with the account's own legitimate activity, can dodge
    that consecutive-pair check entirely, since no single adjacent pair needs to show a
    country change for the account's overall currency footprint to be unusual. This instead
    counts the trailing 24h distinct `currency` values per account directly, with no ordering
    assumption, and flags accounts at or above MULTI_CURRENCY_THRESHOLD -- legitimate accounts
    overwhelmingly transact in one currency, occasionally two for a traveling or cross-border
    cardholder, so three or more distinct currencies within a day is already an unusual spread
    worth a look.
    """
    account_window_24h = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-86400, 0)
    )

    return df.withColumn(
        "distinct_currencies_24h",
        F.approx_count_distinct("currency").over(account_window_24h),
    ).withColumn(
        "is_multi_currency_24h",
        F.col("distinct_currencies_24h") >= MULTI_CURRENCY_THRESHOLD,
    )


def add_merchant_category_diversity_feature(df: DataFrame) -> DataFrame:
    """Flags an account transacting across an unusually wide spread of merchant categories.

    `add_currency_diversity_feature` looks at currency spread, and `add_first_time_merchant_feature`
    flags a single unfamiliar merchant, but neither says anything about an account suddenly
    spanning many unrelated *categories* of merchant in a short window -- a classic signal once
    a stolen card clears its first test authorization and gets run through whatever a fraudster
    can reach next (gas, electronics, a wire-transfer-adjacent service, jewelry), rather than the
    handful of categories a single legitimate cardholder's own routine normally touches in a day.
    Mirrors `add_currency_diversity_feature`'s windowing and shape exactly, partitioned on
    `account_id` and counting distinct `merchant_category` instead of `currency`.
    """
    account_window_24h = (
        Window.partitionBy("account_id")
        .orderBy(F.col("transaction_ts").cast("long"))
        .rangeBetween(-86400, 0)
    )

    return df.withColumn(
        "distinct_merchant_categories_24h",
        F.approx_count_distinct("merchant_category").over(account_window_24h),
    ).withColumn(
        "is_wide_merchant_category_spread_24h",
        F.col("distinct_merchant_categories_24h") >= MERCHANT_CATEGORY_DIVERSITY_THRESHOLD,
    )


def build_fraud_feature_set(df: DataFrame, merchant_risk_lookup: DataFrame) -> DataFrame:
    df = add_transaction_velocity_features(df)
    df = add_geo_velocity_feature(df)
    df = add_device_reuse_feature(df)
    df = add_ip_reuse_feature(df)
    df = add_amount_deviation_feature(df)
    df = add_first_time_merchant_feature(df)
    df = add_new_device_for_account_feature(df)
    df = add_merchant_risk_score(df, merchant_risk_lookup)
    df = add_round_amount_feature(df)
    df = add_night_transaction_feature(df)
    df = add_currency_diversity_feature(df)
    df = add_merchant_category_diversity_feature(df)
    return df
