<div align="center">

<img src="flutter_app/assets/icon/karl_duet_icon.png" alt="Karl Duet Icon" width="112" />

# Karl Duet

**Self-hosted 24/7 AI NOC email assistant, VIP auto-ack guard & Siri-style voice Jarvis.**  
Built for high-volume operations inboxes, running **100% on free LLM tiers** and **local open-source Whisper STT**.

[![Python 3.12+](https://img.shields.io/badge/Python-3.12%2B-3776AB?logo=python&logoColor=white)](pyproject.toml)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20%7C%20Linux%20%7C%20Web-02569B?logo=flutter&logoColor=white)](flutter_app)
[![FastAPI](https://img.shields.io/badge/FastAPI-REST%20%2B%20WebSockets-009688?logo=fastapi&logoColor=white)](src/emailbot/api.py)
[![Whisper Local STT](https://img.shields.io/badge/STT-faster--whisper%20%2B%20Silero%20VAD-E07352)](src/emailbot/llm/voice.py)
[![Docker](https://img.shields.io/badge/Docker-Compose%20Ready-2496ED?logo=docker&logoColor=white)](docker-compose.yml)
[![Tests](https://img.shields.io/badge/Tests-631%20Passing-22C55E)](#running-tests)

[Why Karl Duet](#why-karl-duet) · [Architecture](#architecture) · [Features](#features) · [Free LLM Pool](#10-provider-free-llm-failover-pool) · [5-Min Setup](#5-minute-quick-start) · [Mobile & Desktop App](#flutter-app-android--linux--web) · [Commands](#commands--api-reference)

</div>

## Why Karl Duet?

Operations and NOC engineers get buried under **hundreds to thousands of automated alerts every day**, while a single 7:00 AM `@mention` from your manager hidden inside a routine report thread can ruin your morning if you miss it.

Karl Duet solves this for **$0/month** on any Linux laptop or free-tier VPS:

- **Zero-token local triage:** Crushes 90%+ of routine monitoring noise (`3 NOC FYI`) locally in Python with **0 LLM calls**, while firing instant alerts for real incidents (`1 NOC Act now`) and deduplicated pings for `2 NOC Watch`.
- **Never miss your boss or a client:** Detects human replies *inside* automated report threads, drafts a 1-2 sentence acknowledgment in **your real writing voice**, waits a randomized 90-240s human delay with 1-tap cancel/edit, and aborts automatically if you already replied manually.
- **Hands-free Siri-style Voice Jarvis:** Talk directly to your inbox, calendar, weather, news, and shift tasks from Android (animated `JarvisOrb` overlay + `"Hey Jarvis"` wake word) or **2-way Telegram Voice Notes**, transcribed 100% locally via `SYSTRAN/faster-whisper` + Silero VAD.

---

## Architecture

```mermaid
graph TD
    IN["Gmail & Google Calendar"] --> S0["Stage 0: Local NOC Classifier<br/>0 LLM tokens, metric-aware"]

    S0 -->|Routine FYI| ARC["Auto-Label, Mark Read & Archive"]
    S0 -->|Act Now or Watch| WR["War-Room Engine<br/>Correlator, Slow-Bleed & Blasts"]
    S0 -->|VIP or Human Mention| SEC["Prompt Guard & Local PII Redactor"]

    SEC --> LLM["10-Provider Free LLM Router<br/>Auto-Discovery, Key Pools & Cooldowns"]
    LLM --> ACT["Atomic Drafts & Delayed Auto-Ack<br/>Playbooks & Ghost Replies"]

    WR --> DB[("SQLite WAL<br/>Memory, Tribal Brain & SLA Radar")]
    ACT --> DB

    STT["Local faster-whisper & Silero VAD<br/>Filler & Stutter Scrubber"] --> LLM

    DB --> TG["2-Way Telegram Bot<br/>Voice Notes & Inline Approvals"]
    DB --> API["FastAPI REST & WebSockets"]
    API --> APP["Flutter App<br/>Android, Linux, Web & Jarvis Orb"]

    APP -->|Voice| STT
    TG -->|Voice| STT
```

1. **Ingest:** Polls Gmail on a serialized lock (every 45s) and optionally reads Google Calendar meetings.
2. **Local Stage-0 Triage (0 LLM tokens):** Deterministic NOC parser separates `1 NOC Act now`, `2 NOC Watch`, and `3 NOC FYI`, runs blast/correlation/slow-bleed analytics, and extracts human replies inside automated threads.
3. **Protected Free LLM & Local Voice:** Strips prompt injections and redacts PII locally before routing across your configured free LLM pool; voice notes from Android or Telegram transcribe 100% locally via `faster-whisper` + Silero VAD.
4. **Delivery & Safety:** Persists atomic action locks in SQLite WAL and streams live updates to Telegram and the Flutter Android/Linux/Web app over FastAPI + WebSockets.

---

## Features

| Area | What's Included |
| :--- | :--- |
| **NOC & War-Room Intelligence** | • **3-Tier Local Classifier** (`1 NOC Act now`, `2 NOC Watch`, `3 NOC FYI`) using **0 tokens**<br>• **Per-Message Human-in-Thread Detection:** never mutes a whole thread when a human `@mentions` you inside an automated report<br>• **Root-Cause Blast-Radius Correlator** + **1-Tap RCA Post-Mortem** (WhatsApp & Email ready)<br>• **Predictive Slow-Bleed & Velocity Spike Radar** + **Autonomous Plain-English Watch Missions**<br>• **WhatsApp-Clean Report Formatter** & **1-Tap Branded PNG Share Cards** for messy HTML tables<br>• **Live HTTP Endpoint Monitor** & **Maintenance Shield / Ops Deadlines** |
| **Mail Desk** | • **Whole Conversations:** mail a colleague already answered gets no draft, a client left waiting is noticed, and what you wait for is listed apart<br>• **Reads Every Attachment** before answering: PDF (scans too), Word, Excel, PowerPoint, CSV, images, forwarded mails and zip files<br>• **Honest Drafts:** a draft says what only you can know instead of guessing it; nothing but the timed VIP acknowledgement leaves without your yes |
| **Boss Protection & Speed** | • **Personal Writing DNA** learned locally from your Sent folder (`scripts/learn_style.py`)<br>• **Human-Delay VIP Auto-Ack** (90-240s countdown, atomic race-free claim, auto-cancels if you reply manually)<br>• **Attachment & Screenshot Vision Brain:** reads `CSV`, `XLSX`, `DOCX`, `PDF`, `TXT/LOG`, and error screenshots automatically before drafting<br>• **"What Do I Do Next?" AI Troubleshooting Playbook** with interactive checklist & findings reply writer<br>• **Boss SLA & Silence Radar** + **Follow-Up Nudges** + **1-Tap Interim Update**<br>• **One-Thumb Speed Triage Swipe Deck** & **1-Tap End-of-Day Wrap-Up** |
| **Voice Jarvis & Personal OS** | • **Siri-Style Full-Screen Voice Overlay** (`JarvisOrb` with tap-to-talk, press-and-hold, live mic meter, tap-to-interrupt, swipe-down dismiss)<br>• **Always-Active `"Hey Jarvis"` Wake Word** (Android `SpeechRecognizer`, single mic-owner state machine, background pause, echo prevention)<br>• **Native Android Device Hands:** Book rides on Bolt, Uber, and Yango, place direct Dual-SIM phone calls by contact name, carrier (`on MTN`, `on Telecel`, `on SIM 2`), or number (with emoji/Unicode-proof fuzzy Contacts lookup, speakerphone support, and autonomous spoken voice picking), draft WhatsApp & SMS messages by contact name, auto-play Spotify tracks & playlists (`:play` URIs) & control playback/volume, search YouTube, launch Google Maps turn-by-turn directions & nearby search, order food via Bolt Food / Glovo / Hubtel / Chowdeck / Uber Eats, set native alarms & timers, toggle flashlight, and launch any installed app<br>• **Claude-Voice Grade Local STT (`faster-whisper` + Hardware DSP + Silero VAD):** Android `AudioRecord` (`VOICE_COMMUNICATION`) with hardware `NoiseSuppressor`, `AcousticEchoCanceler`, and `AutomaticGainControl` capturing lossless 16kHz PCM WAV + server-side 85Hz crowd-rumble filter, RMS normalization, Silero VAD, and filler/stutter scrubbing ($0 cloud STT cost)<br>• **Live World & Market Tools (0 API keys):** Live FX rates & currency conversion (USD/GBP/EUR to GHS), live Gold (`XAU/USD`) & Crypto (BTC/ETH/SOL), live web search, exact local/world time, live rain & weather forecast (Open-Meteo), trending Ghana news (RSS), and Smart Schedule Planner<br>• **Google Calendar (Work OAuth + Personal iCal `.ics`):** Connect a Work Google Calendar via PKCE loopback sign-in or paste any personal Google Calendar Secret iCal link right from the phone app<br>• **Long-Term Memory Vault**, **Auto-Mined Tribal Brain ("Who Owns What")**, **Personal Reminders**, and **2-Way Telegram Voice/Text Jarvis** |
| **Safety & Privacy** | • **Prompt-Injection Defenses:** Strips hidden CSS (`display:none`, `font-size:0`), HTML comments, and bidi/zero-width tricks<br>• **Local PII Redaction:** Masks phone numbers, IPv4 addresses, API keys, and case IDs before cloud LLM calls<br>• **Verified `From:` Lock:** Replies can only target the verified original sender (never hijacked by email body instructions)<br>• **Safe Defaults:** Starts with `VIP_AUTO_ACK_ENABLED=false` and `AUTO_ARCHIVE_FYI=false`; atomic DB locking prevents duplicate sends |

---

## 10-Provider Free LLM Failover Pool

Just paste one or more free API keys into `.env`. Every configured provider automatically joins the failover chain, discovers its best available chat models from `/models` (cached 12h), and tracks rate-limit cooldowns **per key** (supporting comma-separated key pools like `GROQ_API_KEY=key1,key2`):

| Provider | Env Variable | Free Tier Notes | Signup |
| :--- | :--- | :--- | :--- |
| **Groq** *(Primary)* | `GROQ_API_KEY` | Ultra-fast, separate per-model rate-limit buckets | [console.groq.com](https://console.groq.com) |
| **Cerebras** | `CEREBRAS_API_KEY` | Extremely fast free daily quota | [cloud.cerebras.ai](https://cloud.cerebras.ai) |
| **OpenRouter `:free`** | `OPENROUTER_API_KEY` | Auto-ranked free catalog + endpoint uptime filter | [openrouter.ai/keys](https://openrouter.ai/keys) |
| **SambaNova Cloud** | `SAMBANOVA_API_KEY` | Free tier with rate limits | [cloud.sambanova.ai](https://cloud.sambanova.ai) |
| **NVIDIA NIM** | `NVIDIA_API_KEY` | Free developer access | [build.nvidia.com](https://build.nvidia.com) |
| **GitHub Models** | `GITHUB_MODELS_TOKEN` | Free with GitHub PAT (`Models: read`) | [github.com/settings/tokens](https://github.com/settings/personal-access-tokens) |
| **Cloudflare Workers AI** | `CLOUDFLARE_API_TOKEN` + `CLOUDFLARE_ACCOUNT_ID` | Free daily neuron allowance | [dash.cloudflare.com](https://dash.cloudflare.com) |
| **Google Gemini** | `GEMINI_API_KEY` | Free tier (`gemini-3.5-flash-lite`, `gemini-2.5-flash`) | [aistudio.google.com](https://aistudio.google.com) |
| **Mistral La Plateforme** | `MISTRAL_API_KEY` | Free Experiment tier | [console.mistral.ai](https://console.mistral.ai) |
| **Local Ollama** | `OLLAMA_BASE_URL` | 100% offline / private fallback (`--profile local-llm`) | [ollama.com](https://ollama.com) |
| **Anthropic Claude** *(Optional paid)* | `ANTHROPIC_API_KEY` | Dependable backstop (`claude-haiku-5-5`) | [console.anthropic.com](https://console.anthropic.com) |

> **Privacy Tip:** In `LLM_PRIVACY_MODE=strict`, OpenRouter automatically filters out endpoints that train on or retain prompts. Check each provider's current free-tier data terms before enabling it on confidential work mail.

---

## 5-Minute Quick Start

### 1. Clone & Configure
```bash
git clone https://github.com/Karlson19/Karl-Duet.git
cd Karl-Duet

cp .env.example .env
cp config/rules.example.yaml config/rules.yaml
```

Edit `.env` with your identity, at least one free LLM key, your Telegram bot credentials, and a random API token for the Flutter app:
```bash
# Generate a strong API_AUTH_TOKEN for the Flutter app:
python3 -c "import secrets; print(secrets.token_urlsafe(32))"
```
Edit `config/rules.yaml` to set `persona.display_name` and your manager's email under `vip_senders`.

### 2. Authorize Gmail (One-Time Local Bootstrap)
1. Open [Google Cloud Console](https://console.cloud.google.com) → create a project → enable **Gmail API**.
2. Configure **OAuth consent screen**:
   - **Google Workspace work account:** Choose **Internal** *(recommended: skips verification and tokens don't expire every 7 days)*.
   - **Personal `@gmail.com`:** Choose **External**, add yourself as a test user, then switch Publishing Status to **In Production**.
3. Go to **Credentials → Create Credentials → OAuth client ID → Desktop app**, download the JSON, and save it to `data/credentials.json`.
4. Bootstrap your refresh token once:
   ```bash
   python3 -m venv .venv
   .venv/bin/pip install -e ".[dev]"
   .venv/bin/python scripts/auth_gmail.py
   ```
   *(Optional)* Auto-discover your inbox templates and clone your personal writing style locally:
   ```bash
   .venv/bin/python scripts/analyze_inbox.py --limit 200
   .venv/bin/python scripts/learn_style.py --write
   ```

### 3. Set Up Telegram (Optional but Recommended)
1. Message `@BotFather` → `/newbot` → paste token into `TELEGRAM_BOT_TOKEN`.
2. Message `@userinfobot` → paste your numeric ID into `TELEGRAM_ALLOWED_CHAT_ID`.
3. Send `/start` to your new bot once.

### 4. Launch 24/7 with Docker Compose
Keep `VIP_AUTO_ACK_ENABLED=false` for your first run to verify alerts and drafts, then flip it to `true`:
```bash
docker compose up -d --build
```
Check health & logs:
```bash
docker compose logs -f emailbot
```
Want a 100% local Ollama fallback container too?
```bash
docker compose --profile local-llm up -d --build
docker compose exec ollama ollama pull qwen2.5:7b
```

> **Whisper STT Note:** On first startup, `faster-whisper` (`base.en` INT8) downloads ~145 MB once into `./data/whisper_cache` and stays warm in RAM (~250 MB total container usage). Tune `LOCAL_WHISPER_MODEL` (`tiny.en` / `base.en` / `small.en`) and `WHISPER_CPU_THREADS` in `.env`.

---

## Flutter App (Android · Linux · Web)

The companion app ([flutter_app/](flutter_app/)) gives you the live **Radar**, **War-Room**, **Duet AI**, **Siri-style Jarvis Voice Overlay**, **Feed**, **Approval Queue**, **Rules Studio**, and **System** console, plus Android lock-screen watchdog alerts and a Home Screen widget.

```bash
cd flutter_app
flutter pub get

# Launch Linux desktop app (reads API_AUTH_TOKEN from ../.env automatically)
../scripts/run_flutter.sh linux

# Build release Android ARM64 APK pre-configured for your server URL
EMAILBOT_URL="https://your-server-url:8443" ../scripts/run_flutter.sh apk
```

### The App's Screens

- **Today, Mail, Jarvis, Alerts, More.** Write every reply that is owed with one tap, then go through them one by one.
- **Hands free:** "Hey Jarvis, write all my replies", then "go through my replies". Each is read out; say *send it*, *skip it*, or what should change. Only the word "send" sends a mail.
- **Natural voice (optional):** under More, Voice and phone, the app fetches a voice of about 145 MB ([Supertonic 3](https://huggingface.co/Supertone/supertonic-3)) and speaks with it on the phone itself. Without it, Android's own voice is used.
- The build script fetches the speech engine ([sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), checked by its SHA-256).

### One-Tap Google Calendar Setup
Once the server is running and the phone app is connected, open **System → Connections → Google Calendar → Connect**. The app uses a local loopback PKCE flow in your phone's real browser, with no Cloud Console URLs or keys to copy-paste.

> **Security Warning:** Never commit or publicly share compiled APKs or desktop bundles built with `--dart-define=EMAILBOT_TOKEN=...`, as the token is compiled into the binary.

---

## Commands & API Reference

<details>
<summary><strong>Telegram 2-Way Pocket Jarvis Commands</strong> (click to expand)</summary>

Send any **voice note** or **plain-English message** directly to your bot, or use slash commands:

| Command | Action |
| :--- | :--- |
| `/status` | Bot health, pause/quiet state, today's metrics, active LLM cooldowns |
| `/brief` | On-demand NOC Morning Brief (includes today's Google Calendar meetings if connected) |
| `/eod` | 1-tap End-of-Day Wrap-Up summary (WhatsApp/Slack ready) |
| `/sla` | Boss SLA & Silence Radar: threads waiting on your update |
| `/who <topic>` | Query Auto-Mined Tribal Brain ("who usually handles GTBank / testbed?") |
| `/remember <fact>` | Save a permanent fact to Jarvis's Long-Term Memory Vault |
| `/memories` | List stored Jarvis memories |
| `/remind <when> <task>` | Add a natural-language timed reminder (e.g. `/remind in 30m check logs`) |
| `/tasks` | View open personal reminders & tasks |
| `/followups` | List auto-acked VIP threads awaiting your real follow-up |
| `/pending` | List queued delayed auto-acks & open approval drafts |
| `/pause [hours]` / `/resume` | Pause or resume VIP auto-acks (alerts & drafts continue) |
| `/quiet [hours]` / `/unquiet` | Mute `2 NOC Watch` pings (`1 NOC Act now` & VIP alerts never mute) |

</details>

<details>
<summary><strong>REST & WebSocket API Endpoints</strong> (requires <code>API_ENABLED=true</code>)</summary>

All routes except `/api/health` require `Authorization: Bearer <API_AUTH_TOKEN>` (or `?token=` on WebSocket):

- **Core & Live Stream:** `GET /api/health` · `GET /api/status` · `GET /api/llm/health` · `GET /api/audit` · `WS /api/ws`
- **Mail Desk:** `GET /api/today` · `POST /api/today/done` · `/snooze` · `GET /api/conversations?view=yours|clients|waiting|all&q=` · `GET /api/conversations/{id}` · `POST /api/conversations/{id}/start`
- **Inbox & Actions:** `GET /api/inbox` · `GET /api/messages/{id}` · `/whatsapp` · `/thread` · `/playbook` · `/ghost-drafts` · `/deja-vu` · `POST /api/messages/{id}/magic-reply` · `/reply` · `/forward`
- **Approvals & Follow-Ups:** `GET /api/pending` · `POST /api/pending/{id}/send` · `/cancel` · `/discard` · `/revise` · `GET /api/followups` · `GET /api/sla-radar`
- **War-Room & Automation:** `GET /api/incidents` · `GET /api/blasts` · `GET /api/correlations` · `GET /api/predictions` · `GET /api/missions` · `GET /api/monitors` · `GET /api/tribal` · `GET /api/triage-deck` · `GET /api/eod-wrapup`
- **Voice, Jarvis & Connections:** `POST /api/chat` · `POST /api/voice/transcribe` · `GET /api/memories` · `GET /api/tasks` · `GET /api/connections` · `POST /api/connections/{id}/start` · `POST /api/connections/finish` · `GET /api/calendar/agenda`
- **Rules Hot-Reload:** `GET /api/rules` · `PUT /api/rules` · `POST /api/rules/propose`

</details>

<details>
<summary><strong>Project Structure</strong></summary>

```text
Karl-Duet/
├── config/
│   └── rules.example.yaml       # Copy to config/rules.yaml & customize VIP + NOC rules
├── data/                        # Runtime SQLite DB, OAuth tokens & Whisper cache (gitignored)
├── scripts/
│   ├── auth_gmail.py            # One-time Gmail OAuth bootstrap
│   ├── analyze_inbox.py         # Local header-only recurring template analyzer
│   ├── learn_style.py           # Extracts real reply examples from Sent mail
│   └── run_flutter.sh           # Launches/builds Flutter app with .env token
├── src/emailbot/
│   ├── api.py                   # FastAPI REST + WebSocket server
│   ├── config.py                # Typed settings + multi-key pool loader
│   ├── db.py                    # Async SQLite WAL state & atomic action locks
│   ├── connections/             # One-tap PKCE Google OAuth + read-only Calendar
│   ├── approvals/               # 2-way Telegram Voice/Text bot + ntfy push
│   ├── engine/                  # Pipeline, Playbooks, Correlator, Memory, Tribal Brain, Jarvis Tools
│   ├── llm/                     # 10-provider free router, model discovery, Vision, local faster-whisper
│   ├── mail/                    # Gmail client, Stage-0 NOC parser, Attachments, WhatsApp formatter
│   └── security/                # Prompt-injection sanitizer & local PII redactor
├── flutter_app/                 # Android, Linux & Web companion app (Siri-style Jarvis Orb)
├── tests/                       # 231 backend unit, API, mail desk, attachment, connection, provider & regression tests
├── Dockerfile
└── docker-compose.yml
```

</details>

---

## Running Tests

```bash
# Backend tests (231 tests: pipeline, mail desk, attachments, races, security, providers, connections, voice, API)
.venv/bin/pytest -v

# Flutter analyzer & widget tests (400 tests: every screen at four sizes, mail flows, conversations, voice, connections)
cd flutter_app && flutter analyze && flutter test
```
