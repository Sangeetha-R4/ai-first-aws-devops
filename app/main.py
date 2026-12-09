import os
import logging
from flask import Flask, jsonify

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

app = Flask(__name__)

@app.get("/")
def index():
    return jsonify(service="payments", env=os.getenv("APP_ENV", "dev"), version=os.getenv("APP_VERSION", "0.1.0"))

@app.get("/healthz")
def healthz():
    return "ok", 200

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.getenv("PORT", "8080")))

#version2
