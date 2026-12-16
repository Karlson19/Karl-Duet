# Karl Duet — Self-Hosted 24/7 AI NOC Email Assistant & Personal Jarvis

A lightweight, 24/7 self-hosted AI email assistant, NOC operations console, and personal voice Jarvis built to run on **100% free tiers** (`Groq`, `OpenRouter :free`, optional local `Ollama`, and local **`SYSTRAN/faster-whisper` + Silero VAD** speech-to-text) — paired with a **2-way Telegram Voice/Text Bot** and a **Flutter Android / Linux / Web** companion app.

> **Security Note:** This repository contains zero personal credentials, API keys, OAuth tokens, or email databases. Follow the quick setup below to connect your own Gmail, Telegram bot, and free LLM keys.

---

## Core Capabilities

### 1. Zero-Token NOC Triage & War-Room Intelligence
- **3-Tier Deterministic NOC Classifier (`1 NOC Act now` / `2 NOC Watch` / `3 NOC FYI`):** Classifies server monitors, SMS delivery alerts, blast updates, USSD thresholds, spam alerts, and fraud review cases **100% locally in Python** (0 LLM tokens).
- **Per-Message Human-in-Automated-Thread Detection:** Never mutes entire threads. If your manager or a teammate replies inside an automated report thread and `@mentions` you, it immediately surfaces as **`1 NOC Act now`**.
- **Root-Cause Blast-Radius Correlator & 1-Tap RCA Post-Mortem:** Automatically links upstream server alerts to downstream client/bank delivery drops and formats clean WhatsApp/Email RCAs.
- **Predictive Slow-Bleed & Spike Radar + Autonomous Watch Missions:** Detects multi-hour degradation trends and evaluates plain-English standing watch rules 24/7.
- **WhatsApp-Clean Report Formatter & 1-Tap PNG Share Cards:** Converts messy HTML stat tables into copy-ready WhatsApp summaries or branded PNG images.

### 2. VIP / Manager Auto-Ack, SLA Radar & Writing DNA
- **Human-Like VIP Auto-Ack:** Learns your personal writing voice from your Sent folder (`scripts/learn_style.py`), drafts concise 1–2 sentence acknowledgments with zero AI clichés, and waits a randomized 90–240s delay window with `[Cancel]` / `[Send Now]` / `[Edit]` controls — automatically aborting if you already replied manually.
- **"What Do I Do Next?" AI Troubleshooting Playbook & Attachment Brain:** Reads attached `CSV`, `XLSX`, `DOCX`, `PDF`, `TXT/LOG`, and error screenshots automatically so drafts never ask for details already in an attachment, and produces step-by-step investigation checklists.
- **Boss SLA & Silence Radar + Follow-Up Nudges:** Tracks every thread where you acknowledged or were mentioned and offers 1-tap interim status updates so nothing slips through the cracks.

### 3. Personal Jarvis & Local Open-Source Voice STT
- **Local `SYSTRAN/faster-whisper` + Silero VAD (`vad_filter=True`):** Runs 100% locally in Docker (zero cloud STT cost) and automatically ignores pauses plus scrubs spoken fillers (`"errrrm"`, `"hmmmmm"`, `"uh"`, `"um"`, repeated stutters). No cloud fallback: voice never leaves your server. Default model `base.en` (~1 s per 10 s note on 4 CPU threads); set `LOCAL_WHISPER_MODEL=small.en` for the best accuracy.
- **Always-Active `"Hey Jarvis"` Wake-Word Mode (Android):** Hands-free voice assistant with live **Ghana/World Time**, **Accra/Ghana Rain & Weather Forecast** (Open-Meteo, no API key), **Trending Ghana News** (RSS, no API key), and **Smart Schedule Planner**.
- **2-Way Telegram Pocket Jarvis:** Send voice notes or free text directly to your Telegram bot, plus `/remember`, `/memories`, `/remind`, `/tasks`, `/sla`, `/who`, `/eod`, `/brief`, `/status`, `/pause`, `/quiet`.
- **Jarvis Long-Term Memory Vault, Auto-Mined Tribal Knowledge ("Who Owns What"), Personal Reminders, 1-Tap End-of-Day Wrap-Up, and One-Thumb Speed Triage Swipe Deck.**

---

## Quick Setup Guide

### 1. Copy Example Configs
```bash
cp .env.example .env
cp config/rules.example.yaml config/rules.yaml
```
Edit `.env` to set:
- `USER_EMAIL`, `USER_DISPLAY_NAME`, `USER_ALIASES`, `TIMEZONE`
- Free LLM keys: `GROQ_API_KEY` ([console.groq.com](https://console.groq.com)) and/or `OPENROUTER_API_KEY` ([openrouter.ai/keys](https://openrouter.ai/keys))
- `TELEGRAM_BOT_TOKEN` (from `@BotFather`) and `TELEGRAM_ALLOWED_CHAT_ID` (from `@userinfobot`)
- `API_ENABLED=true` and a random `API_AUTH_TOKEN`:
  ```bash
  python3 -c "import secrets; print(secrets.token_urlsafe(32))"
  ```

Edit `config/rules.yaml` to set your `persona.display_name`, your manager's email under `vip_senders`, and any team-specific NOC patterns.

### 2. Google Workspace / Gmail OAuth Setup (Free)
1. Open [Google Cloud Console](https://console.cloud.google.com) -> create a project -> enable **Gmail API**.
2. Configure **OAuth consent screen**:
   - **Google Workspace work account:** Choose **Internal** (no verification needed and refresh tokens do not expire after 7 days).
   - **Personal `@gmail.com`:** Choose **External**, add yourself as a test user, then switch Publishing Status to **In Production**.
3. Go to **Credentials -> Create Credentials -> OAuth client ID -> Desktop app**, download the JSON, and save it as `data/credentials.json`.
4. Authorize once locally:
   ```bash
   python3 -m venv .venv
   .venv/bin/pip install -e ".[dev]"
   .venv/bin/python scripts/auth_gmail.py
   ```
   *(Optional)* Scan inbox templates & learn your personal reply style locally:
   ```bash
   .venv/bin/python scripts/analyze_inbox.py --limit 200
   .venv/bin/python scripts/learn_style.py --write
   ```

### 3. Run 24/7 with Docker Compose
Start in safe mode first (`VIP_AUTO_ACK_ENABLED=false` in `.env`) to verify Telegram alerts and drafts, then enable `VIP_AUTO_ACK_ENABLED=true`:
```bash
docker compose up -d --build
```
Optional bundled local Ollama fallback:
```bash
docker compose --profile local-llm up -d --build
docker compose exec ollama ollama pull qwen2.5:7b
```

### 4. Build / Run the Flutter App (Android, Linux Desktop, Web)
Requires [Flutter SDK](https://docs.flutter.dev/get-started/install):
```bash
cd flutter_app
flutter pub get

# Run on Linux desktop (reads API_AUTH_TOKEN from ../.env)
../scripts/run_flutter.sh linux

# Build release Android ARM64 APK pointing at your server URL
EMAILBOT_URL="https://your-server.example.com:8443" ../scripts/run_flutter.sh apk
```
> **Tip:** Never commit compiled APKs or desktop binaries that embed `--dart-define=EMAILBOT_TOKEN=...`.

---

## Running Tests
```bash
# Backend unit & API tests
.venv/bin/pytest -v

# Flutter analyzer & responsive/safe-area widget tests
cd flutter_app && flutter analyze && flutter test
```
