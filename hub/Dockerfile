# Duka POS Hub image. Python 3.12 as fixed in the project plan.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /srv

# Install dependencies first so Docker caches this layer between code changes.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

# Run as an unprivileged user; /data holds the SQLite DB (a mounted volume).
RUN useradd --create-home --uid 10001 hub && mkdir -p /data && chown hub:hub /data
USER hub

EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=3s CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/healthz')"
# --forwarded-allow-ips '*': trust X-Forwarded-For from Caddy, which runs in another container
# (not 127.0.0.1). Safe because port 8000 is only reachable inside the Docker network
# (docker-compose `expose`, not `ports`). Without it every caller looks like Caddy, and the
# invite-code guess limit would block everyone at once.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
