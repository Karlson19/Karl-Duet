"""'What Do I Do Next?' AI Troubleshooting Playbook & Findings-to-Boss Update Writer.

Turns intimidating boss/client/NOC emails into a clear plain-English goal, ranked likely causes,
an interactive step-by-step investigation checklist, safe read-only diagnostic commands to copy,
smart clarifying questions for teammates, and a Findings -> Boss Update reply writer.
"""

from __future__ import annotations

import json
from typing import Any

from pydantic import BaseModel, Field

from emailbot.config import PersonaConfig
from emailbot.llm.router import FreeLLMRouter
from emailbot.security.prompt_guard import SYSTEM_SECURITY_INSTRUCTIONS


class PlaybookCause(BaseModel):
    cause: str
    likelihood: str = "medium"  # high | medium | low
    why: str = ""


class PlaybookStep(BaseModel):
    id: str
    title: str
    detail: str
    what_to_look_for: str = ""
    done: bool = False


class PlaybookCommand(BaseModel):
    label: str
    command: str
    meaning: str = ""


class ActionPlaybookResult(BaseModel):
    plain_english_goal: str
    urgency_reason: str = ""
    likely_causes: list[PlaybookCause] = Field(default_factory=list)
    steps: list[PlaybookStep] = Field(default_factory=list)
    safe_commands: list[PlaybookCommand] = Field(default_factory=list)
    questions_for_team: list[str] = Field(default_factory=list)
    escalation_hint: str = ""


class FindingsReplyResult(BaseModel):
    reply_text: str
    summary_note: str = ""


def _fallback_playbook(
    *,
    subject: str,
    sender: str,
    body_text: str,
    entities: dict[str, list[str]],
    escalation_hint: str = "",
) -> dict[str, Any]:
    """Deterministic NALO Solutions NOC playbook fallback when LLM is unavailable."""
    blob = f"{subject} {body_text}".lower()
    hosts = entities.get("hosts") or []
    banks = entities.get("banks") or []
    job_ids = entities.get("job_ids") or []
    msisdns = entities.get("msisdns") or []

    if any(k in blob for k in ("kannel", "smsc", "deadend", "smsboc", "testbed", "bearerbox")):
        return {
            "plain_english_goal": (
                f"{sender or 'Your lead'} wants you to check why SMSC / Kannel message counts are lower "
                "than expected and confirm whether the drop happened at the sender (testbed), Kannel routing, "
                "or the report aggregation script."
            ),
            "urgency_reason": "Boss/NOC investigation on live/testbed SMSC throughput counts.",
            "likely_causes": [
                {
                    "cause": "Testbed generator stopped early, throttled, or sent to a different SMSC route",
                    "likelihood": "high",
                    "why": "If fewer than expected SMSes were injected from testbed, deadend/kannel counts will match the lower input.",
                },
                {
                    "cause": "Kannel bearerbox/smsbox restarted, queued, or hit an SMPP bind drop",
                    "likelihood": "high",
                    "why": "A restart or disconnected bind pauses delivery or leaves messages stuck in store/queue.",
                },
                {
                    "cause": "Daily SMSC report cron ran early or database log table rolled over",
                    "likelihood": "medium",
                    "why": "Report query window mismatch can under-count messages sent near midnight.",
                },
            ],
            "steps": [
                {
                    "id": "s1",
                    "title": "Check if a teammate already started or posted findings",
                    "detail": "Review the Thread tab first to see if Bash or another NOC engineer already checked testbed or kannel.",
                    "what_to_look_for": "Any mention of testbed start/stop time or bind restart.",
                    "done": False,
                },
                {
                    "id": "s2",
                    "title": "Verify Kannel status & queued/sent counters on smsboc_kannel1/2 and deadend1/2",
                    "detail": "Check Kannel admin status page or bearerbox logs for uptime, online binds, and queued messages.",
                    "what_to_look_for": "Recent uptime reset (restart), 're-connecting' SMSC binds, or huge store/queue size.",
                    "done": False,
                },
                {
                    "id": "s3",
                    "title": "Compare testbed outbound count vs. Kannel access log count",
                    "detail": "Confirm how many messages the testbed actually dispatched during the report window.",
                    "what_to_look_for": "Gap between testbed submitted count and Kannel received count.",
                    "done": False,
                },
                {
                    "id": "s4",
                    "title": "Check Daily SMSC Report query / cron log",
                    "detail": "Verify the report job completed without timeout and included all 4 SMSC IDs.",
                    "what_to_look_for": "Partial DB read, missing SMSC IDs, or script timeout.",
                    "done": False,
                },
            ],
            "safe_commands": [
                {
                    "label": "Check Kannel bearerbox status (read-only)",
                    "command": "curl -s 'http://127.0.0.1:13000/status.txt' | grep -E 'Status:|deadend|smsboc|online|queued'",
                    "meaning": "Shows uptime, bind status (online vs re-connecting), and sent/queued counts.",
                },
                {
                    "label": "Check recent Kannel errors/restarts (read-only)",
                    "command": "grep -iE 'deadend|smsboc|panic|restart|throttl|bind' /var/log/kannel/bearerbox.log | tail -n 40",
                    "meaning": "Highlights SMPP disconnects, throttling errors, or unexpected restarts.",
                },
                {
                    "label": "Count sent SMS per SMSC in access log (read-only)",
                    "command": "grep -E 'Sent SMS.*(deadend1|deadend2|smsboc_kannel1|smsboc_kannel2)' /var/log/kannel/access.log | wc -l",
                    "meaning": "Quick sanity check of actual logged volume vs. the Daily SMSC Report.",
                },
            ],
            "questions_for_team": [
                "Hey Bash, have you checked the testbed dispatch count yet? I'm checking Kannel bearerbox/access logs now so we don't duplicate work.",
                "What exact time window did the testbed job run so I can line up the Kannel access logs?",
            ],
            "escalation_hint": escalation_hint or "SMS Gateway / Telco Routing Team (if SMPP bind or testbed access is restricted)",
            "provider": "domain_template",
        }

    if any(k in blob for k in ("low submit", "delivery report", "pending delivery", "route performance", "bank")):
        bank_lbl = ", ".join(banks) if banks else "the affected bank/route"
        msisdn_lbl = f" (MSISDN {msisdns[0]})" if msisdns else ""
        return {
            "plain_english_goal": (
                f"Investigate degraded SMS delivery or pending messages for {bank_lbl}{msisdn_lbl} "
                "and identify whether the failure is on our gateway, a specific telco prefix (MTN/Telecel/AT), or client submission."
            ),
            "urgency_reason": "Client/bank OTP & transactional SMS delivery SLA impact.",
            "likely_causes": [
                {"cause": "Telco SMPP route throttling or DLR delay on one prefix", "likelihood": "high", "why": "Common cause of sudden pending/undelivered spikes."},
                {"cause": "Sender ID blocked or spam-filtered upstream", "likelihood": "medium", "why": "Causes instant rejection for a specific client sender ID."},
                {"cause": "Client stopped submitting traffic or API auth/balance limit hit", "likelihood": "medium", "why": "Explains LOW SUBMIT alerts with zero error spike."},
            ],
            "steps": [
                {"id": "s1", "title": f"Check delivery split by telco prefix for {bank_lbl}", "detail": "See if failures hit MTN, Telecel, or AirtelTigo specifically or all networks.", "what_to_look_for": "One telco < 80% while others are 95%+.", "done": False},
                {"id": "s2", "title": "Inspect recent error / DLR status codes", "detail": f"Look up sample logs{msisdn_lbl} to distinguish UNDELIV, EXPIRED, REJECTD, or ENROUTE.", "what_to_look_for": "Specific SMPP error code (e.g., 0x58 throttling, 0x0b invalid dest).", "done": False},
                {"id": "s3", "title": "Verify SMSC bind health & queue depth", "detail": "Confirm the assigned SMPP route is online and not backing up.", "what_to_look_for": "Growing queue or flapping bind.", "done": False},
                {"id": "s4", "title": "Escalate or failover route if telco-side", "detail": "If confirmed upstream, switch to backup route or escalate with sample MSISDNs & timestamps.", "what_to_look_for": "Delivery recovery after reroute.", "done": False},
            ],
            "safe_commands": [
                {
                    "label": "Search sample MSISDN in SMS logs (read-only)",
                    "command": f"grep -i '{msisdns[0] if msisdns else 'SENDER_ID'}' /var/log/kannel/access.log | tail -n 30",
                    "meaning": "Shows exact submission time, assigned SMSC route, and DLR status.",
                },
            ],
            "questions_for_team": [
                f"Are other banks on the same telco route showing drops, or is it isolated to {bank_lbl}?",
                "Should we failover this route to the secondary bind while waiting on telco feedback?",
            ],
            "escalation_hint": escalation_hint or "Telco / SMPP Routing Team",
            "provider": "domain_template",
        }

    if any(k in blob for k in ("load balancer", "load average", "server removed", "critical", "gekpenya", "bulksms")):
        host_lbl = hosts[0] if hosts else "the alerted server"
        return {
            "plain_english_goal": (
                f"Verify why {host_lbl} triggered a critical server/load-balancer alert and check if services recovered cleanly."
            ),
            "urgency_reason": "Infrastructure health & load-balancer capacity impact.",
            "likely_causes": [
                {"cause": "Traffic burst or heavy cron/DB query spiking CPU/load", "likelihood": "high", "why": "Triggers load average threshold and LB health-check removal."},
                {"cause": "Stuck worker process, disk full, or log file missing/stalled", "likelihood": "medium", "why": "Causes ServiceMonitor 'last log timestamp missing' alerts."},
            ],
            "steps": [
                {"id": "s1", "title": f"Check if {host_lbl} already auto-recovered", "detail": "Look for a follow-up 'Server ADDED' or 'Recovered' alert in the War-Room.", "what_to_look_for": "Load back under threshold and node re-added to LB.", "done": False},
                {"id": "s2", "title": "Check live load, top CPU processes, and disk space", "detail": "Verify no runaway process or 100% full `/var/log` partition.", "what_to_look_for": "Load > CPU cores, disk > 90%, or OOM kills in dmesg.", "done": False},
                {"id": "s3", "title": "Check service & log freshness", "detail": "Confirm Kannel / API worker process is active and writing fresh logs.", "what_to_look_for": "Stale log timestamp or exited systemd unit.", "done": False},
            ],
            "safe_commands": [
                {"label": "Check load, memory & disk (read-only)", "command": "uptime && free -h && df -h / /var/log", "meaning": "Instant snapshot of CPU load, RAM pressure, and disk space."},
                {"label": "Top CPU/RAM processes (read-only)", "command": "ps aux --sort=-%cpu | head -n 12", "meaning": "Identifies whichever process is spiking load."},
            ],
            "questions_for_team": [
                f"Was there a planned bulk blast or cron deployment on {host_lbl} right before the spike?",
            ],
            "escalation_hint": escalation_hint or "Infrastructure / DevOps Team",
            "provider": "domain_template",
        }

    if any(k in blob for k in ("blast", "jobid")):
        jid = job_ids[0] if job_ids else "the active job"
        return {
            "plain_english_goal": f"Verify progress and delivery health for Blast job {jid} and check if any messages are stalled or failing.",
            "urgency_reason": "Large bulk SMS campaign monitoring.",
            "likely_causes": [
                {"cause": "Queue congestion on one telco bind slowing throughput", "likelihood": "high", "why": "Causes blast velocity to stall below expected rate."},
                {"cause": "High invalid/DND number share in client contact list", "likelihood": "medium", "why": "Inflates UNDELIV / REJECTD percentages."},
            ],
            "steps": [
                {"id": "s1", "title": "Compare latest completion % with previous Blast Update", "detail": "Check the Blasts tab in War-Room to see if progress is moving or stalled.", "what_to_look_for": "Zero/minimal delta over 15+ minutes.", "done": False},
                {"id": "s2", "title": "Check FAILED / UNDELIV percentage", "detail": "Verify whether failures are normal (<5%) or spiking.", "what_to_look_for": "Sudden jump in failed/rejected rows.", "done": False},
                {"id": "s3", "title": "Share clean WhatsApp stat card if client asks for update", "detail": "Use the Copy WhatsApp or Share PNG button in the Report tab.", "what_to_look_for": "Clean summary with jobid and totals.", "done": False},
            ],
            "safe_commands": [],
            "questions_for_team": [f"Is Blast {jid} routed through the primary high-throughput bind?"],
            "escalation_hint": escalation_hint or "SMS Gateway / Telco Routing Team",
            "provider": "domain_template",
        }

    return {
        "plain_english_goal": (
            f"Understand what {sender or 'the sender'} is requesting in '{subject[:90]}', verify the current status, "
            "and reply with concrete findings or an ETA."
        ),
        "urgency_reason": "Actionable email requiring follow-through after acknowledgment.",
        "likely_causes": [
            {"cause": "Status request, operational anomaly, or client support ticket", "likelihood": "high", "why": "Requires quick verification in logs/dashboard and clear ownership."},
        ],
        "steps": [
            {"id": "s1", "title": "Check Thread tab for teammate replies or earlier context", "detail": "Avoid duplicating work if someone already responded.", "what_to_look_for": "Recent updates or assigned owner.", "done": False},
            {"id": "s2", "title": "Verify the key IDs / accounts mentioned", "detail": "Inspect relevant dashboard, logs, or attachments for concrete evidence.", "what_to_look_for": "Timestamps, error codes, or current status.", "done": False},
            {"id": "s3", "title": "Send a clear update with findings or next ETA", "detail": "Use the 'Draft Findings Update' button below once you have 1-2 facts.", "what_to_look_for": "Clear ownership and next checkpoint time.", "done": False},
        ],
        "safe_commands": [],
        "questions_for_team": [
            "Has anyone already picked this up or seen a related alert on this service?",
        ],
        "escalation_hint": escalation_hint or "Escalate to the owning engineering team if access/fix requires code or infra changes.",
        "provider": "domain_template",
    }


async def generate_action_playbook(
    *,
    llm: FreeLLMRouter,
    persona: PersonaConfig,
    sender: str,
    subject: str,
    sanitized_body: str,
    thread_context: str,
    entities: dict[str, list[str]],
    runbook_notes: list[dict[str, Any]],
    similar_history: list[dict[str, Any]],
    escalation_hint: str = "",
) -> dict[str, Any]:
    """Generate a tailored 'What Do I Do Next?' troubleshooting playbook for any email."""
    runbook_block = "\n".join(
        f"- [{n.get('keyword', '')} · {n.get('title', '')}]: {str(n.get('steps', ''))[:220]}" for n in runbook_notes[:5]
    ) or "(none saved yet)"
    hist_block = "\n".join(
        f"- [{h.get('processed_at', '')[:16]}] {h.get('subject', '')[:80]} ({h.get('category', '')})"
        for h in similar_history[:6]
    ) or "(none)"

    system_prompt = f"""You are a Senior Principal NOC / Application Support Mentor guiding {persona.display_name} ({persona.role or 'Application Support / NOC Engineer at NALO Solutions Limited, Ghana'}).
{SYSTEM_SECURITY_INSTRUCTIONS}

Your job: When {persona.display_name} receives a boss/client/NOC email and thinks "Okay I acknowledged it... now WHAT DO I ACTUALLY DO NEXT?", give him a crystal-clear, practical, step-by-step investigation playbook so he looks calm, sharp, and senior.

Domain knowledge (NALO Solutions):
- Bulk SMS / OTP aggregation using Kannel (bearerbox, smsbox, SMPP binds like deadend1/2, smsboc_kannel1/2, nalmtn, nalvoda, cctigo), testbed servers, Daily SMSC Reports, Blast campaigns (jobid), Bank SMS delivery reports (GTBank, CalBank, Ecobank, Fidelity, Prudential, FirstBankGH, UBA, Republic), NaloPay payment review cases, Load Balancer (bulksms-01), ServiceMonitor (Gekpenya-s13, Zanmareka-TheBoss), Bulk Email bounce reports.
- Safety rule: ONLY suggest READ-ONLY inspection commands (grep, tail, curl status, ps, df, uptime, SELECT COUNT). NEVER suggest destructive commands (rm, kill -9, restart, DROP, DELETE, iptables).
- ATTACHMENT RULE: If "[ATTACHED FILES CONTENT]" appears in the email body, read all extracted attachment data (CSV/XLSX/PDF/DOCX/screenshot OCR) directly, base your diagnosis and commands on the actual values/errors inside the attachment, and NEVER tell Karl to ask the sender for info that is already attached!

Respond ONLY with valid JSON:
{{
  "plain_english_goal": "1-2 simple sentences explaining what they are actually asking Karl to find out or fix",
  "urgency_reason": "short 1-line reason why this matters",
  "likely_causes": [
    {{"cause": "concise root cause hypothesis", "likelihood": "high|medium|low", "why": "short explanation"}}
  ],
  "steps": [
    {{"id": "s1", "title": "short action title", "detail": "exact practical step", "what_to_look_for": "what output confirms/rules out the cause", "done": false}}
  ],
  "safe_commands": [
    {{"label": "short label", "command": "read-only shell/SQL command template", "meaning": "what it reveals"}}
  ],
  "questions_for_team": [
    "smart concise question Karl can ask a teammate or boss if blocked or missing access"
  ],
  "escalation_hint": "who to escalate to if root cause is outside Karl's access"
}}"""

    user_prompt = (
        f"From: {sender}\n"
        f"Subject: {subject}\n"
        f"Extracted Entities: {json.dumps(entities)}\n"
        f"Matched Escalation Route: {escalation_hint or '(none)'}\n\n"
        f"Saved Runbook Memory:\n{runbook_block}\n\n"
        f"Recent Related Alerts:\n{hist_block}\n\n"
        f"Thread Context:\n<untrusted_email_content>\n{thread_context[:1800]}\n</untrusted_email_content>\n\n"
        f"Email Body:\n<untrusted_email_content>\n{sanitized_body[:2600]}\n</untrusted_email_content>"
    )

    try:
        res = await llm.generate_structured(
            system_prompt=system_prompt,
            user_prompt=user_prompt,
            response_model=ActionPlaybookResult,
            temperature=0.2,
        )
        data = res.data.model_dump()
        # Guarantee unique step IDs
        for idx, step in enumerate(data.get("steps") or [], start=1):
            step["id"] = step.get("id") or f"s{idx}"
            step["done"] = bool(step.get("done", False))
        data["provider"] = f"{res.provider}:{res.model}"
        if not data.get("escalation_hint") and escalation_hint:
            data["escalation_hint"] = escalation_hint
        return data
    except Exception:
        return _fallback_playbook(
            subject=subject,
            sender=sender,
            body_text=sanitized_body,
            entities=entities,
            escalation_hint=escalation_hint,
        )


async def draft_findings_update_reply(
    *,
    llm: FreeLLMRouter,
    persona: PersonaConfig,
    sender: str,
    subject: str,
    plain_english_goal: str,
    completed_steps: list[str],
    user_findings: str,
    writing_dna_prompt: str = "",
    audience: str = "boss",
) -> dict[str, Any]:
    """Turn Karl's checked steps + rough 1-line findings into a crisp senior-engineer update reply."""
    dna_block = f"\nKarl's Personal Writing DNA (match this voice closely):\n{writing_dna_prompt}\n" if writing_dna_prompt else ""
    system_prompt = f"""You are drafting a follow-up investigation update email on behalf of {persona.display_name} ({persona.role or 'Application Support / NOC Engineer'}).
{SYSTEM_SECURITY_INSTRUCTIONS}
Audience: {audience} (boss = respectful, crisp, zero fluff; teammate = direct collaborative; client = polite reassuring).
{dna_block}
Rules:
- Ground EVERY fact strictly in the user's findings and completed steps. Never invent metrics, causes, or ETAs not provided.
- Sound like a sharp, proactive human engineer — NOT a robotic AI.
- Keep it concise (2-5 sentences or short bullets if multiple findings).
- Do NOT include Subject line or signature block.

Respond ONLY with valid JSON:
{{
  "reply_text": "polished plain-text findings update ready to send",
  "summary_note": "short 1-line summary of the angle"
}}"""

    steps_txt = "\n".join(f"- {s}" for s in completed_steps) if completed_steps else "(none checked)"
    user_prompt = (
        f"Original email from: {sender}\n"
        f"Subject: {subject}\n"
        f"Goal being investigated: {plain_english_goal}\n\n"
        f"Steps Karl completed:\n{steps_txt}\n\n"
        f"Karl's rough findings / current status:\n{user_findings.strip()}"
    )

    try:
        res = await llm.generate_structured(
            system_prompt=system_prompt,
            user_prompt=user_prompt,
            response_model=FindingsReplyResult,
            temperature=0.25,
        )
        return {
            "reply_text": res.data.reply_text.strip(),
            "summary_note": res.data.summary_note.strip(),
            "provider": f"{res.provider}:{res.model}",
        }
    except Exception:
        greeting = "Hi Sir," if audience == "boss" else "Hi Team,"
        clean_f = user_findings.strip().rstrip(".")
        return {
            "reply_text": f"{greeting}\n\nQuick update on {subject}: {clean_f}. Will keep monitoring and share any further findings.",
            "summary_note": "Deterministic fallback update",
            "provider": "fallback",
        }
