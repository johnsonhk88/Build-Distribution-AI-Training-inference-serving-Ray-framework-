from __future__ import annotations

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=None,
        extra="ignore",
        populate_by_name=True,
    )

    remote_api_key: str = Field(default="", validation_alias="REMOTE_API_KEY")
    inference_upstream: str = Field(
        default="http://127.0.0.1:8000",
        validation_alias="INFERENCE_UPSTREAM",
    )
    inference_engine: str = Field(
        default="vllm",
        validation_alias="INFERENCE_ENGINE",
    )
    host: str = Field(default="127.0.0.1", validation_alias="REMOTE_API_HOST")
    port: int = Field(default=8088, validation_alias="REMOTE_API_PORT")
    model_id: str = Field(default="", validation_alias="MODEL_ID")
    model_profile: str = Field(default="", validation_alias="MODEL_PROFILE")
    served_model_name: str = Field(default="", validation_alias="SERVED_MODEL_NAME")
    mlflow_tracking_uri: str = Field(default="", validation_alias="MLFLOW_TRACKING_URI")
