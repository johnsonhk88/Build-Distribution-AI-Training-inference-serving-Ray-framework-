ARG MLFLOW_VERSION=3.17.2
FROM ghcr.io/mlflow/mlflow:v${MLFLOW_VERSION}

# MLflow's server needs boto3 to write proxied artifacts to RustFS/S3.
USER root
RUN pip install --no-cache-dir "boto3>=1.34"
USER 1000

EXPOSE 5000
