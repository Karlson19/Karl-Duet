#!/usr/bin/env python3
"""Add a free AI key without ever pasting it into a chat.

    .venv/bin/python scripts/add_ai_key.py nvidia
    .venv/bin/python scripts/add_ai_key.py cloudflare --server user@host

Asks for the key (nothing is shown while you paste), tries it with one tiny question, and only then
saves it in .env here and, with --server, in ~/emailbot/.env there, followed by a restart of the bot.
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import time
from getpass import getpass
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "src"))

from emailbot.llm.providers import KEY_FIELDS, PRESETS, pick_models  # noqa: E402

# Runs here and, sent over ssh, on the server. Keeps every key that is already there.
MERGE = r'''
import json, os, sys
path, new = sys.argv[1], json.loads(sys.stdin.read())
lines = open(path).read().split("\n")
for name, value in new.items():
    at = next((i for i, l in enumerate(lines) if l.startswith(name + "=")), None)
    if at is None:
        lines.append(f"{name}={value}")
        continue
    have = [k.strip() for k in lines[at].split("=", 1)[1].strip("\"' ").split(",") if k.strip()]
    lines[at] = f"{name}=" + (value if name.endswith("_ID") else ",".join(have + [value] * (value not in have)))
tmp = path + ".new"
with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
    f.write("\n".join(lines))
os.replace(tmp, path)
'''


def try_key(provider: str, key: str, account: str) -> str:
    """The model that answered. Raises when none did."""
    preset = PRESETS[provider]
    base = preset.base_url.format(account_id=account).rstrip("/")
    head = {"Authorization": f"Bearer {key}"}
    with httpx.Client(timeout=40, headers=head) as web:
        models = list(preset.fallback_models)
        if preset.models_url is not None:
            listed = web.get(preset.models_url or f"{base}/models").raise_for_status().json()
            rows = listed.get("data", []) if isinstance(listed, dict) else listed
            models = pick_models(preset, [str(r["id"]) for r in rows if isinstance(r, dict) and r.get("id")])
        problem = "no model answered"
        for model in models:
            ask = {"model": model, "messages": [{"role": "user", "content": "Say ok."}], "max_tokens": 200}
            resp = web.post(f"{base}/chat/completions", json=ask)
            if resp.status_code == 200:
                return model
            if resp.status_code in (401, 403):
                raise RuntimeError("the key was refused")
            problem = f"{model} answered with error {resp.status_code}"
    raise RuntimeError(problem)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("provider", choices=sorted(PRESETS))
    parser.add_argument("--server", help="also add it on this server (user@host)")
    args = parser.parse_args()
    preset = PRESETS[args.provider]

    print(f"{preset.label}. Make a key here: {preset.signup_url}")
    values: dict[str, str] = {}
    account = ""
    if args.provider == "cloudflare":
        account = input("Account ID: ").strip()
        values["CLOUDFLARE_ACCOUNT_ID"] = account
    key = getpass("Paste the key and press Enter (it stays hidden): ").strip()
    if not key or any(c in key for c in " ,\n\"'"):
        print("That does not look like a key. Nothing was saved.")
        return 1
    try:
        model = try_key(args.provider, key, account)
    except (httpx.HTTPError, RuntimeError) as exc:
        status = getattr(getattr(exc, "response", None), "status_code", None)
        print(f"The key did not work ({f'error {status}' if status else exc}). Nothing was saved.")
        return 1
    print(f"It works: {model} answered.")

    values[KEY_FIELDS[args.provider].upper()] = key
    env = ROOT / ".env"
    if env.exists():
        shutil.copy2(env, ROOT / "data" / f"env-before-{time.strftime('%Y%m%d-%H%M%S')}")
    else:
        env.touch(0o600)
    data = json.dumps(values)
    subprocess.run([sys.executable, "-c", MERGE, str(env)], input=data, text=True, check=True)
    print("Saved on this computer.")
    if args.server:
        # Over stdin, so the key never shows up in a process list
        script = "import io, sys\nsys.argv = ['merge', 'emailbot/.env']\nsys.stdin = io.StringIO(" + repr(data) + ")\n" + MERGE
        subprocess.run(["ssh", args.server, "python3 -"], input=script, text=True, check=True)
        subprocess.run(["ssh", args.server, "cd emailbot && docker compose up -d emailbot"], check=True)
        print("Saved on the server, and the bot is restarting with it.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
