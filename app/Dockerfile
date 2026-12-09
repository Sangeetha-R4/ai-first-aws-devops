# ---------- stage 1: build the dependencies ----------
FROM python:3.12-slim AS builder

WORKDIR /app

# requirements first — this layer is reused until requirements.txt changes
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install \
      --timeout 120 --retries 5 \
      -r requirements.txt


# ---------- stage 2: runtime ----------
FROM python:3.12-slim

WORKDIR /app

# only the installed packages cross from the builder — not pip's cache,
# not the compiler, not the build toolchain
COPY --from=builder /install /usr/local

# code last, because it changes most often
COPY main.py .

# fixed UID: matters when a volume is mounted, and for policy audits
RUN useradd --create-home --uid 10001 appuser
USER appuser

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/healthz').status==200 else 1)"

CMD ["python", "main.py"]