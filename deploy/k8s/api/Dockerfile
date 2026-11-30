FROM python:3.12-slim

WORKDIR /app
COPY pyproject.toml README.md ./
COPY src ./src
COPY configs ./configs
RUN pip install --no-cache-dir --upgrade pip && pip install --no-cache-dir .

ENV REMOTE_API_HOST=0.0.0.0
ENV REMOTE_API_PORT=8088
ENV INFERENCE_UPSTREAM=http://inference:8000
ENV MODEL_PROFILES_FILE=/app/configs/model-profiles.yaml
EXPOSE 8088

USER 65534:65534
CMD ["python", "-m", "ray_ai_platform.remote_api"]
