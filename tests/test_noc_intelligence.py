"""Tests for metric-aware NOC intelligence parser, HTML-in-plain-text fix, and outage storm correlator."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from emailbot.config import load_rules
from emailbot.db import Database
from emailbot.engine.pipeline import EmailPipeline
from emailbot.llm.router import FreeLLMRouter
from emailbot.mail.base import EmailMessage
from emailbot.mail.noc_intelligence import analyze_noc_alert_smart
from emailbot.security.sanitizer import sanitize_email_content
from tests.test_pipeline import FakeApprovals, FakeMailProvider, _build_settings


def test_sanitizer_parses_raw_html_sent_inside_text_plain() -> None:
    raw_html_in_plain = (
        "<!DOCTYPE html><html><body><h4>API PROCESSING TIME</h4>"
        "<table><tr><td>ECOBANK</td><td>0.00030</td></tr></table></body></html>"
    )
    san = sanitize_email_content(body_text=raw_html_in_plain, body_html="")
    assert "<!DOCTYPE" not in san.text
    assert "ECOBANK" in san.text
    assert "0.00030" in san.text


def test_api_latency_demotes_healthy_and_escalates_spikes() -> None:
    healthy = EmailMessage(
        id="1",
        thread_id="t1",
        from_name="NALO NOC",
        from_email="nalo-noc@nalovas.com",
        subject="API LATENCY",
        body_text="<html><table><tr><td>ECOBANK</td><td>0.00030</td></tr><tr><td>POSTPAID_API</td><td>0.06363</td></tr></table></html>",
    )
    res_ok = analyze_noc_alert_smart(healthy)
    assert res_ok is not None
    assert res_ok.tier == "fyi"
    assert res_ok.notify_telegram is False
    assert "POSTPAID_API=0.064s" in res_ok.summary

    spike = EmailMessage(
        id="2",
        thread_id="t2",
        from_name="NALO NOC",
        from_email="nalo-noc@nalovas.com",
        subject="API LATENCY",
        body_text="<html><table><tr><td>ECOBANK</td><td>4.52</td></tr><tr><td>SMS_GW</td><td>0.02</td></tr></table></html>",
    )
    res_spike = analyze_noc_alert_smart(spike)
    assert res_spike is not None
    assert res_spike.tier == "act_now"
    assert res_spike.notify_telegram is True
    assert "ECOBANK=4.52s" in res_spike.summary


def test_ussd_threshold_dedups_per_account_and_shortcode() -> None:
    msg = EmailMessage(
        id="u1",
        thread_id="tu1",
        from_name="NALO Solutions Limited",
        from_email="nalo-noc@nalovas.com",
        subject="USSD THRESHOLD LIMIT",
        body_text="<html><body>Account name: SourceCode_LTD<br/>Extension: *920*61#<br/>Current balance: 0<br/>Threshold Set: 200</body></html>",
    )
    res = analyze_noc_alert_smart(msg)
    assert res is not None
    assert res.tier == "watch"
    assert res.dedup_minutes == 360
    assert "sourcecode_ltd_920_61" in res.dedup_key
    assert "Balance: 0" in res.summary


def test_blast_attempt_and_blast_update_scale_by_volume_and_failure_rate() -> None:
    mega = EmailMessage(
        id="b1",
        thread_id="tb1",
        from_name="NALO Solutions Limited",
        from_email="nalo-noc@nalovas.com",
        subject="BLAST ATTEMPT",
        body_text="<html><body>Account name: bigclient<br/>Number of recipients: 250000</body></html>",
    )
    res_mega = analyze_noc_alert_smart(mega)
    assert res_mega is not None and res_mega.tier == "act_now" and "250,000" in res_mega.summary

    medium = EmailMessage(
        id="b2",
        thread_id="tb2",
        from_name="NALO Solutions Limited",
        from_email="nalo-noc@nalovas.com",
        subject="BLAST ATTEMPT",
        body_text="<html><body>Account name: odibetsghana<br/>Number of recipients: 23873</body></html>",
    )
    res_med = analyze_noc_alert_smart(medium)
    assert res_med is not None and res_med.tier == "watch" and "23,873" in res_med.summary

    failing_upd = EmailMessage(
        id="b3",
        thread_id="tb3",
        from_name="NALO NOC",
        from_email="nalo-noc@nalovas.com",
        subject="BLAST UPDATE for ecobankccentre",
        body_text="jobid => bulk.1<br/>TOTAL - 500000<br/>Acknowledged: 200000 40.0%<br/>Delivered: 150000 30.0%<br/>Undelivered: 100000 20.0%<br/>Expired: 50000 10.0%",
    )
    res_fail = analyze_noc_alert_smart(failing_upd)
    assert res_fail is not None and res_fail.tier == "act_now" and "30.0%" in res_fail.summary


def test_low_submit_escalates_on_high_failure_and_watches_healthy() -> None:
    ok_low = EmailMessage(
        id="l1",
        thread_id="tl1",
        from_name="NALO NOC",
        from_email="nalo-noc@nalovas.com",
        subject="LOW SUBMIT!!! - SMS DELIVERY REPORT - PRUDENTIAL",
        body_text="<table><tr><td>ACK/</td><td>40</td><td>32%</td></tr><tr><td>DELIVRD</td><td>86</td><td>68%</td></tr><tr><td>UNDELIV</td><td>0</td><td>0%</td></tr><tr><td>TOTAL:</td><td>126</td></tr></table>",
    )
    r1 = analyze_noc_alert_smart(ok_low)
    assert r1 is not None and r1.tier == "watch" and "68" in r1.summary

    bad_low = EmailMessage(
        id="l2",
        thread_id="tl2",
        from_name="NALO NOC",
        from_email="nalo-noc@nalovas.com",
        subject="LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
        body_text="<table><tr><td>ACK/</td><td>0</td><td>0%</td></tr><tr><td>DELIVRD</td><td>10</td><td>10%</td></tr><tr><td>UNDELIV</td><td>50</td><td>50%</td></tr><tr><td>REJECTD</td><td>40</td><td>40%</td></tr><tr><td>TOTAL:</td><td>100</td></tr></table>",
    )
    r2 = analyze_noc_alert_smart(bad_low)
    assert r2 is not None and r2.tier == "act_now" and "FAILURE" in r2.summary


@pytest.mark.asyncio
async def test_incident_storm_correlator_flags_multi_server_outage() -> None:
    db = Database(":memory:")
    await db.connect()
    try:
        settings = _build_settings()
        rules = load_rules(Path("config/rules.example.yaml"))
        mail = FakeMailProvider()
        approvals = FakeApprovals()
        pipeline = EmailPipeline(
            settings=settings,
            rules=rules,
            db=db,
            mail=mail,
            llm=FreeLLMRouter(settings, db),
            approvals=approvals,
        )

        t0 = datetime(2026, 12, 15, 8, 10, tzinfo=timezone.utc)
        srv1 = EmailMessage(
            id="s1",
            thread_id="ts1",
            from_name="ServiceMonitor",
            from_email="eamo@nalosolutions.com",
            subject="[CRITICAL] Zanmareka-TheBoss — Critical",
            body_text="• Zanmareka-TheBoss — Last kannel log missing",
        )
        srv2 = EmailMessage(
            id="s2",
            thread_id="ts2",
            from_name="ServiceMonitor",
            from_email="eamo@nalosolutions.com",
            subject="[CRITICAL] Gekpenya-s13 — Critical",
            body_text="• Gekpenya-s13 — Load average 25.65",
        )

        await pipeline.process_message(srv1, now=t0)
        await pipeline.process_message(srv2, now=t0 + timedelta(minutes=2))

        assert len(approvals.noc_alerts) == 2
        assert "CORRELATED OUTAGE" not in approvals.noc_alerts[0]["snippet"]
        assert "CORRELATED OUTAGE" in approvals.noc_alerts[1]["snippet"]
        assert "HOST:Gekpenya-s13" in approvals.noc_alerts[1]["snippet"]
        assert "HOST:Zanmareka-TheBoss" in approvals.noc_alerts[1]["snippet"]
    finally:
        await db.close()
