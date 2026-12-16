FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

# Create unprivileged user for 24/7 operation
RUN groupadd --gid 1000 emailbot && \
    useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash emailbot

COPY pyproject.toml README.md ./
COPY src ./src
COPY scripts ./scripts
COPY config/rules.example.yaml ./config/rules.example.yaml

RUN pip install --no-cache-dir . && \
    mkdir -p /app/data /app/config && \
    chown -R emailbot:emailbot /app

USER emailbot

HEALTHCHECK --interval=60s --timeout=10s --start-period=30s --retries=3 \
    CMD python -c "import os, time, sys; p=os.getenv('HEALTH_FILE_PATH','data/heartbeat'); sys.exit(0 if os.path.exists(p) and (time.time()-os.path.getmtime(p))<300 else 1)"

ENTRYPOINT ["emailbot"]
