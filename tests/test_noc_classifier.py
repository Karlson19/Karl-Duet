"""Unit tests for Stage 0 zero-token NOC and human-in-automated-thread classification."""

from __future__ import annotations

from pathlib import Path

from emailbot.config import RulesConfig, Settings, load_rules
from emailbot.mail.base import EmailMessage
from emailbot.mail.noc_classifier import classify_stage0


def _make_settings_and_rules() -> tuple[Settings, RulesConfig]:
    settings = Settings(
        user_email="alex@company.example.com",
        user_display_name="Alex",
        user_aliases="Alex,AlexM,alex",
        auto_archive_fyi=False,
    )
    rules = load_rules(Path("config/rules.example.yaml"))
    rules.vip_senders[0].emails = ["boss@nalosolutions.com"]
    return settings, rules


def test_automated_daily_smsc_report_goes_to_fyi_zero_tokens() -> None:
    settings, rules = _make_settings_and_rules()
    msg = EmailMessage(
        id="m1",
        thread_id="t_smsc",
        from_raw="NALO NOC <noc-alerts@nalosolutions.com>",
        from_name="NALO NOC",
        from_email="noc-alerts@nalosolutions.com",
        to_emails=["noc@company.example.com"],
        subject="Daily SMSC Report",
        body_text="Daily SMSC Report for 2026-12-13 SMSC NAME SMS COUNT...",
        labels=["INBOX", "UNREAD"],
    )
    res = classify_stage0(msg, settings, rules)
    assert res.kind == "automated_noc"
    assert res.tier == "fyi"
    assert res.label == "3 NOC FYI"
    assert res.notify_telegram is False


def test_boss_reply_inside_automated_daily_smsc_thread_is_promoted_to_vip() -> None:
    """Critical real-world case: boss replies inside the automated Daily SMSC Report thread."""
    settings, rules = _make_settings_and_rules()
    msg = EmailMessage(
        id="m2",
        thread_id="t_smsc",
        from_raw="Eric Boss <boss@nalosolutions.com>",
        from_name="Eric Boss",
        from_email="boss@nalosolutions.com",
        to_emails=["teammate@company.example.com", "alex@company.example.com", "noc@company.example.com"],
        subject="Re: Daily SMSC Report",
        headers={
            "list-id": "<noc.nalosolutions.com>",
            "list-unsubscribe": "<mailto:noc+unsubscribe@company.example.com>",
        },
        body_text="@Alex please find out why the counts here on the report are lower. Please acknowledge.",
        labels=["INBOX", "UNREAD"],
    )
    res = classify_stage0(msg, settings, rules)
    assert res.kind == "human"
    assert res.vip_rule is not None
    assert res.vip_rule.name == "Boss / Team Lead"


def test_human_colleague_on_internal_list_is_not_treated_as_automated() -> None:
    settings, rules = _make_settings_and_rules()
    msg = EmailMessage(
        id="m3",
        thread_id="t_client",
        from_raw="Samir Patel <samir@company.example.com>",
        from_name="Samir Patel",
        from_email="samir@company.example.com",
        to_emails=["noc@company.example.com"],
        subject="PENDING DELIVERY OF SMS (SENDER: BankA)",
        headers={"list-unsubscribe": "<mailto:noc+unsubscribe@company.example.com>"},
        body_text="Please can we have an update on this?",
        labels=["INBOX"],
    )
    res = classify_stage0(msg, settings, rules)
    assert res.kind == "human"
    assert res.vip_rule is None


def test_servicemonitor_critical_and_spam_detection_route_to_act_now() -> None:
    settings, rules = _make_settings_and_rules()

    crit = EmailMessage(
        id="m4",
        thread_id="t_sm",
        from_raw="ServiceMonitor <monitor@nalosolutions.com>",
        from_name="ServiceMonitor",
        from_email="monitor@nalosolutions.com",
        subject="[CRITICAL] Gekpenya-s13 — Critical",
        body_text="Last kannel log timestamp is missing",
        labels=["INBOX"],
    )
    res_crit = classify_stage0(crit, settings, rules)
    assert res_crit.kind == "automated_noc"
    assert res_crit.tier == "act_now"
    assert res_crit.label == "1 NOC Act now"
    assert res_crit.notify_telegram is True

    spam_alert = EmailMessage(
        id="m5",
        thread_id="t_spam",
        from_raw="NALO Solutions Limited <alerts@nalosolutions.com>",
        from_name="NALO Solutions Limited",
        from_email="alerts@nalosolutions.com",
        subject="SPAM DETECTION",
        body_text="URGENT- SMS SPAM ALERT Dear Team...",
        labels=["INBOX"],
    )
    res_spam = classify_stage0(spam_alert, settings, rules)
    assert res_spam.kind == "automated_noc"
    assert res_spam.tier == "act_now"
    assert res_spam.label == "1 NOC Act now"


def test_load_balancer_down_vs_added_tiering() -> None:
    settings, rules = _make_settings_and_rules()

    down = EmailMessage(
        id="m6",
        thread_id="t_lb1",
        from_name="NOC ALERT",
        from_email="noc@company.example.com",
        subject="LOAD BALANCER ALERT - Server REMOVED",
        body_text="Server bulksms-01 was REMOVED from Load Balancer due to high load.",
        labels=["INBOX"],
    )
    assert classify_stage0(down, settings, rules).tier == "act_now"

    added = EmailMessage(
        id="m7",
        thread_id="t_lb2",
        from_name="NOC ALERT",
        from_email="noc@company.example.com",
        subject="LOAD BALANCER ALERT - Server ADDED",
        body_text="Server bulksms-01 has been ADDED back to Load Balancer after load normalized.",
        labels=["INBOX"],
    )
    assert classify_stage0(added, settings, rules).tier == "watch"


def test_low_submit_dedups_per_bank_client() -> None:
    settings, rules = _make_settings_and_rules()

    m_fid = EmailMessage(
        id="m8",
        thread_id="t_ls1",
        from_name="NALO NOC",
        from_email="noc@company.example.com",
        subject="LOW SUBMIT!!! - SMS DELIVERY REPORT - FIDELITY",
        labels=["INBOX"],
    )
    m_pru = EmailMessage(
        id="m9",
        thread_id="t_ls2",
        from_name="NALO NOC",
        from_email="noc@company.example.com",
        subject="LOW SUBMIT!!! - SMS DELIVERY REPORT - PRUDENTIAL",
        labels=["INBOX"],
    )
    r_fid = classify_stage0(m_fid, settings, rules)
    r_pru = classify_stage0(m_pru, settings, rules)
    assert r_fid.tier == "watch"
    assert r_fid.dedup_key == "sms_delivery_anomaly:fidelity"
    assert r_pru.dedup_key == "sms_delivery_anomaly:prudential"


def test_self_sent_emails_are_skipped() -> None:
    settings, rules = _make_settings_and_rules()
    msg = EmailMessage(
        id="m10",
        thread_id="t_self",
        from_email="alex@company.example.com",
        subject="Re: Daily SMSC Report",
        labels=["SENT"],
    )
    assert classify_stage0(msg, settings, rules).kind == "skip_self_or_system"
