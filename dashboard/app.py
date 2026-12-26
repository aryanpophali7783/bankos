import os
from decimal import Decimal

import pandas as pd
import psycopg2
import streamlit as st

st.set_page_config(page_title="BankOS", layout="wide")


@st.cache_data(ttl=300)
def q(sql):
    conn = psycopg2.connect(
        host="localhost",
        dbname="finsight_db",
        user="postgres",
        password=os.environ.get("PGPASSWORD", ""),
    )
    try:
        cur = conn.cursor()
        cur.execute(sql)
        cols = [d[0] for d in cur.description]
        df = pd.DataFrame(cur.fetchall(), columns=cols)
    finally:
        conn.close()
    for c in df.columns:
        if len(df) and isinstance(df[c].iloc[0], Decimal):
            df[c] = df[c].astype(float)
    return df


def page_stress():
    st.header("Cross-Domain Stress Monitor")
    st.caption("Composite of loan, card and spending signals. Account signal excluded (see README).")
    bands = q("SELECT stress_band, COUNT(*) AS customers FROM bankos.v_stress_score GROUP BY 1")
    order = ["CRITICAL", "HIGH", "MODERATE", "LOW"]
    bands = bands.set_index("stress_band").reindex(order).fillna(0).astype(int)
    for col, band in zip(st.columns(4), order):
        col.metric(band, int(bands.loc[band, "customers"]))
    st.bar_chart(bands["customers"])
    st.subheader("Highest-stress customers")
    top = q(
        """
        SELECT customer_id, full_name, occupation_type, city,
               loan_score, card_score, spend_score,
               composite_stress_score, stress_band
        FROM bankos.v_stress_score
        ORDER BY composite_stress_score DESC
        LIMIT 25
        """
    )
    st.dataframe(top, use_container_width=True, hide_index=True)


def page_conflict():
    st.header("AUM vs NPA Conflict")
    st.caption("Where aggressive loan recovery could cost more in deposits and investments than the loan is worth. Only loans with a balance still owed are included.")
    zones = q("SELECT conflict_zone, COUNT(*) AS customers FROM bankos.v_aum_npa_conflict GROUP BY 1")
    zone_order = ["PROTECT_RELATIONSHIP", "MONITOR", "PURSUE_RECOVERY", "NO_CONFLICT"]
    zones = zones.set_index("conflict_zone").reindex(zone_order).fillna(0).astype(int)
    for col, z in zip(st.columns(4), zone_order):
        col.metric(z.replace("_", " ").title(), int(zones.loc[z, "customers"]))
    st.subheader("Delinquent customers to handle carefully (NPA, SMA-1, SMA-2)")
    st.caption("SMA-0 rows are excluded because a few days late with a tiny balance is a weak signal.")
    conflict = q(
        """
        SELECT customer_id, full_name, loan_status_band, max_dpd,
               outstanding_loan, total_relationship_value,
               relationship_to_loan_ratio, conflict_zone
        FROM bankos.v_aum_npa_conflict
        WHERE loan_status_band IN ('NPA', 'SMA-2', 'SMA-1')
        ORDER BY total_relationship_value DESC
        """
    )
    st.dataframe(conflict, use_container_width=True, hide_index=True)


def page_retention():
    st.header("Cohort Retention by First Product")
    st.caption("Retained = customer still has a transaction at least N months after their first product. Only customers old enough to be observed at N months are counted.")
    ret = q(
        """
        SELECT cohort, customers, retained_6m_pct, retained_12m_pct,
               retained_24m_pct, active_last_90d_pct
        FROM bankos.v_cohort_retention
        ORDER BY customers DESC
        """
    )
    st.dataframe(ret, use_container_width=True, hide_index=True)
    st.bar_chart(ret.set_index("cohort")[["retained_6m_pct", "retained_12m_pct", "retained_24m_pct"]])
    st.info("Finding: first product does not meaningfully predict retention in this dataset. Differences between cohorts are within a few points and the cohorts are small.")


def page_corroboration():
    st.header("Loan and Card Corroboration")
    st.caption("A stress flag on one product is checked against the other. CONFIRMED_MULTI = both flag. EARLY_SIGNAL = holds both, only one flags. UNCORROBORABLE = flagged but holds only one product.")
    corr = q(
        """
        SELECT flag_result, COUNT(*) AS customers
        FROM bankos.v_loan_card_corroboration
        GROUP BY 1 ORDER BY 2 DESC
        """
    )
    st.bar_chart(corr.set_index("flag_result")["customers"])
    st.subheader("Flagged customers")
    flagged = q(
        """
        SELECT customer_id, full_name, occupation_type, has_loan, has_card,
               loan_max_dpd, card_repay_pct, flag_result
        FROM bankos.v_loan_card_corroboration
        WHERE flag_result <> 'NOT_FLAGGED'
        ORDER BY flag_result, loan_max_dpd DESC
        """
    )
    st.dataframe(flagged, use_container_width=True, hide_index=True)


def page_segmentation():
    st.header("Customer Segmentation")
    st.caption("Segments are derived from balances, AUM and repayment behaviour. Customers holding only an account are left UNCLASSIFIED because there is too little signal.")
    seg = q(
        """
        SELECT customer_segment, COUNT(*) AS customers
        FROM bankos.v_customer_segmentation
        GROUP BY 1 ORDER BY 2 DESC
        """
    )
    st.bar_chart(seg.set_index("customer_segment")["customers"])
    tiers = q(
        """
        SELECT engagement_tier, COUNT(*) AS customers
        FROM bankos.v_customer_segmentation
        GROUP BY 1 ORDER BY 2 DESC
        """
    )
    st.dataframe(tiers, use_container_width=True, hide_index=True)
    st.subheader("Browse customers")
    tier_pick = st.selectbox("Engagement tier", ["All"] + tiers["engagement_tier"].tolist())
    sql = """
        SELECT customer_id, full_name, occupation_type, city, engagement_tier,
               customer_segment, total_aum, avg_balance, repayment_pct,
               max_dpd, dpd_classification
        FROM bankos.v_customer_segmentation
    """
    if tier_pick != "All":
        sql += " WHERE engagement_tier = '" + tier_pick.replace("'", "''") + "'"
    sql += " ORDER BY total_aum DESC NULLS LAST LIMIT 200"
    st.dataframe(q(sql), use_container_width=True, hide_index=True)


PAGES = {
    "Stress Monitor": page_stress,
    "AUM vs NPA Conflict": page_conflict,
    "Cohort Retention": page_retention,
    "Loan/Card Corroboration": page_corroboration,
    "Customer Segmentation": page_segmentation,
}

st.title("BankOS")
choice = st.radio("Dashboard", list(PAGES.keys()), horizontal=True, label_visibility="collapsed")
st.divider()
PAGES[choice]()