"""Model registry and profile resolution.

The YAML registry is the single source of truth for download, serving,
evaluation, and training metadata. Shell scripts call this module through
``scripts/modelctl.sh`` so model IDs and paths are never hardcoded twice.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import sys
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any, Mapping

try:  # Keep the error readable when a minimal host python is used.
    import yaml
except ImportError:  # pragma: no cover - exercised only on misconfigured hosts
    yaml = None  # type: ignore[assignment]


DEFAULT_MODELS_DIR = Path("/var/lib/ai-platform/models")
DEFAULT_ETC_DIR = Path("/etc/ai-platform")
REGISTRY_FILENAME = "model-profiles.yaml"
REPO_ROOT = Path(__file__).resolve().parents[2]
ENGINES = ("vllm", "sglang")
MODEL_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$")
PROFILE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")


class ModelConfigError(ValueError):
    """Invalid registry, profile, or model path."""


@dataclass(frozen=True)
class EngineProfile:
    tool_call_parser: str = ""
    reasoning_parser: str = ""
    language_model_only: bool = False
    extra_args: tuple[str, ...] = ()
    mem_fraction_static: float | None = None


@dataclass(frozen=True)
class TrainingProfile:
    base_model_id: str = ""
    method: str = "lora"
    lora_r: int = 16
    lora_alpha: int = 32
    lora_dropout: float = 0.05
    max_seq_length: int = 4096
    target_modules: str = "all-linear"
    mlflow_experiment: str = "ai-platform-training"


@dataclass(frozen=True)
class EvaluationProfile:
    dataset: str = ""
    metrics: tuple[str, ...] = ("latency",)


@dataclass(frozen=True)
class ModelProfile:
    profile_id: str
    model_id: str
    node_role: str = "main-server"
    precision: str = "auto"
    text_only: bool = False
    max_model_len: int = 4096
    minimum_free_vram_gib: float = 0.0
    revision: str = ""
    served_model_name: str = ""
    engine: str = "vllm"
    gpu_memory_utilization: float = 0.90
    dtype: str = "auto"
    trust_remote_code: bool = False
    model_path: str = ""
    vllm: EngineProfile = field(default_factory=EngineProfile)
    sglang: EngineProfile = field(default_factory=EngineProfile)
    training: TrainingProfile = field(default_factory=TrainingProfile)
    evaluation: EvaluationProfile = field(default_factory=EvaluationProfile)


@dataclass(frozen=True)
class ModelRegistry:
    default_profile: str
    profiles: Mapping[str, ModelProfile]
    source: Path

    def get(self, profile_id: str | None = None) -> ModelProfile:
        selected = profile_id or self.default_profile
        try:
            return self.profiles[selected]
        except KeyError as exc:
            known = ", ".join(sorted(self.profiles))
            raise ModelConfigError(
                f"unknown model profile {selected!r}; known profiles: {known}"
            ) from exc


@dataclass(frozen=True)
class ResolvedModel:
    profile: ModelProfile
    host_path: Path
    subpath: str
    served_model_name: str
    engine: str
    models_dir: Path

    def to_env(self, *, k8s: bool = False) -> dict[str, str]:
        profile = self.profile
        container_path = f"/models/{self.subpath}" if k8s else "/model"
        values = {
            "MODEL_PROFILE": profile.profile_id,
            "MODEL_ID": profile.model_id,
            "MODEL_REVISION": profile.revision,
            "SERVED_MODEL_NAME": self.served_model_name,
            "MODEL_SUBPATH": self.subpath,
            "MODEL_PATH": container_path,
            "MODEL_TEXT_ONLY": _bool_text(profile.text_only),
            "MAX_MODEL_LEN": str(profile.max_model_len),
            "GPU_MEMORY_UTILIZATION": _number_text(profile.gpu_memory_utilization),
            "MODEL_DTYPE": profile.dtype,
            "MODEL_TRUST_REMOTE_CODE": _bool_text(profile.trust_remote_code),
            "MINIMUM_FREE_VRAM_GIB": _number_text(profile.minimum_free_vram_gib),
            "INFERENCE_ENGINE": self.engine,
            "VLLM_TOOL_CALL_PARSER": profile.vllm.tool_call_parser,
            "VLLM_REASONING_PARSER": profile.vllm.reasoning_parser,
            "VLLM_LANGUAGE_MODEL_ONLY": _bool_text(profile.vllm.language_model_only),
            "VLLM_EXTRA_ARGS_JSON": json.dumps(list(profile.vllm.extra_args)),
            "SGLANG_TOOL_CALL_PARSER": profile.sglang.tool_call_parser,
            "SGLANG_REASONING_PARSER": profile.sglang.reasoning_parser,
            "SGLANG_EXTRA_ARGS_JSON": json.dumps(list(profile.sglang.extra_args)),
            "SGLANG_MEM_FRACTION_STATIC": _number_text(
                profile.sglang.mem_fraction_static
                if profile.sglang.mem_fraction_static is not None
                else profile.gpu_memory_utilization
            ),
            "MLFLOW_EXPERIMENT": profile.training.mlflow_experiment,
        }
        if not k8s:
            values["MODEL_HOST_PATH"] = str(self.host_path)
        return values


def _bool_text(value: bool) -> str:
    return "1" if value else "0"


def _number_text(value: float) -> str:
    return f"{float(value):g}"


def _as_bool(value: Any, *, default: bool = False) -> bool:
    if value is None:
        return default
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    return str(value).strip().lower() in {"1", "true", "yes", "on", "enabled"}


def _as_int(value: Any, *, name: str) -> int:
    try:
        return int(value)
    except (TypeError, ValueError) as exc:
        raise ModelConfigError(f"{name} must be an integer, got {value!r}") from exc


def _as_float(value: Any, *, name: str) -> float:
    try:
        return float(value)
    except (TypeError, ValueError) as exc:
        raise ModelConfigError(f"{name} must be a number, got {value!r}") from exc


def _mapping(value: Any) -> Mapping[str, Any]:
    return value if isinstance(value, Mapping) else {}


def _string_list(value: Any, *, name: str) -> tuple[str, ...]:
    if value is None or value == "":
        return ()
    if isinstance(value, str):
        return tuple(shlex.split(value))
    if not isinstance(value, (list, tuple)):
        raise ModelConfigError(f"{name} must be a list of strings")
    result = []
    for item in value:
        if not isinstance(item, (str, int, float)):
            raise ModelConfigError(f"{name} entries must be strings")
        result.append(str(item))
    return tuple(result)


def _engine_profile(raw: Any, *, sglang: bool = False) -> EngineProfile:
    data = _mapping(raw)
    return EngineProfile(
        tool_call_parser=str(data.get("tool_call_parser") or "").strip(),
        reasoning_parser=str(data.get("reasoning_parser") or "").strip(),
        language_model_only=_as_bool(data.get("language_model_only"), default=False),
        extra_args=_string_list(data.get("extra_args"), name="extra_args"),
        mem_fraction_static=(
            _as_float(data["mem_fraction_static"], name="mem_fraction_static")
            if sglang and data.get("mem_fraction_static") not in (None, "")
            else None
        ),
    )


def _training_profile(raw: Any) -> TrainingProfile:
    data = _mapping(raw)
    return TrainingProfile(
        base_model_id=str(data.get("base_model_id") or "").strip(),
        method=str(data.get("method") or "lora").strip(),
        lora_r=_as_int(data.get("lora_r", 16), name="lora_r"),
        lora_alpha=_as_int(data.get("lora_alpha", 32), name="lora_alpha"),
        lora_dropout=_as_float(data.get("lora_dropout", 0.05), name="lora_dropout"),
        max_seq_length=_as_int(data.get("max_seq_length", 4096), name="max_seq_length"),
        target_modules=str(data.get("target_modules") or "all-linear").strip(),
        mlflow_experiment=str(
            data.get("mlflow_experiment") or "ai-platform-training"
        ).strip(),
    )


def _evaluation_profile(raw: Any) -> EvaluationProfile:
    data = _mapping(raw)
    metrics = data.get("metrics") or ["latency"]
    return EvaluationProfile(
        dataset=str(data.get("dataset") or "").strip(),
        metrics=_string_list(metrics, name="evaluation.metrics"),
    )


def default_registry_path() -> Path:
    explicit = os.environ.get("MODEL_PROFILES_FILE")
    if explicit:
        return Path(explicit).expanduser()
    etc_path = Path(os.environ.get("AI_PLATFORM_ETC_DIR", DEFAULT_ETC_DIR)) / REGISTRY_FILENAME
    if etc_path.is_file():
        return etc_path
    repo_path = REPO_ROOT / "configs" / REGISTRY_FILENAME
    if repo_path.is_file():
        return repo_path
    return etc_path


def load_registry(path: str | Path | None = None, *, models_dir: str | Path | None = None) -> ModelRegistry:
    if yaml is None:
        raise ModelConfigError(
            "PyYAML is required; install it in the platform venv (pip install PyYAML)"
        )
    registry_path = Path(path).expanduser() if path else default_registry_path()
    try:
        raw = yaml.safe_load(registry_path.read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise ModelConfigError(
            f"model registry not found: {registry_path}; run setup/main-server/15 or 19"
        ) from exc
    except OSError as exc:
        raise ModelConfigError(f"cannot read model registry {registry_path}: {exc}") from exc

    if not isinstance(raw, Mapping):
        raise ModelConfigError(f"model registry must be a mapping: {registry_path}")

    raw_profiles = raw.get("profiles")
    if isinstance(raw_profiles, Mapping):
        entries = []
        for profile_id, value in raw_profiles.items():
            item = dict(_mapping(value))
            item.setdefault("profile_id", str(profile_id))
            entries.append(item)
    elif isinstance(raw_profiles, list):
        entries = [dict(_mapping(item)) for item in raw_profiles]
    else:
        raise ModelConfigError("model registry must contain a `profiles` list or mapping")

    profiles: dict[str, ModelProfile] = {}
    models_root = _models_dir(models_dir)
    for item in entries:
        profile_id = str(item.get("profile_id") or "").strip()
        if not profile_id or not PROFILE_ID_RE.match(profile_id):
            raise ModelConfigError(f"invalid profile_id: {profile_id!r}")
        if profile_id in profiles:
            raise ModelConfigError(f"duplicate profile_id: {profile_id}")
        model_id = str(item.get("model_id") or "").strip()
        if model_id and not MODEL_ID_RE.match(model_id):
            raise ModelConfigError(
                f"invalid model_id for profile {profile_id}: {model_id!r}; "
                "expected a Hugging Face repo such as org/name"
            )
        engine = str(item.get("engine") or "vllm").strip().lower()
        if engine not in ENGINES:
            raise ModelConfigError(
                f"invalid engine for profile {profile_id}: {engine!r}; expected one of {ENGINES}"
            )
        profile = ModelProfile(
            profile_id=profile_id,
            model_id=model_id,
            node_role=str(item.get("node_role") or "main-server").strip(),
            precision=str(item.get("precision") or "auto").strip(),
            text_only=_as_bool(item.get("text_only"), default=False),
            max_model_len=_as_int(item.get("max_model_len", 4096), name="max_model_len"),
            minimum_free_vram_gib=_as_float(
                item.get("minimum_free_vram_gib", 0), name="minimum_free_vram_gib"
            ),
            revision=str(item.get("revision") or "").strip(),
            served_model_name=str(item.get("served_model_name") or "").strip(),
            engine=engine,
            gpu_memory_utilization=_as_float(
                item.get("gpu_memory_utilization", 0.90),
                name="gpu_memory_utilization",
            ),
            dtype=str(item.get("dtype") or "auto").strip(),
            trust_remote_code=_as_bool(item.get("trust_remote_code"), default=False),
            model_path=str(item.get("path") or item.get("model_path") or "").strip(),
            vllm=_engine_profile(item.get("vllm")),
            sglang=_engine_profile(item.get("sglang"), sglang=True),
            training=_training_profile(item.get("training")),
            evaluation=_evaluation_profile(item.get("evaluation")),
        )
        _validate_profile(profile, models_root)
        profiles[profile_id] = profile

    if not profiles:
        raise ModelConfigError("model registry has no profiles")

    default_profile = str(raw.get("default_profile") or "").strip()
    if not default_profile:
        default_profile = next(iter(profiles))
    if default_profile not in profiles:
        raise ModelConfigError(
            f"default_profile {default_profile!r} is not present in profiles"
        )
    return ModelRegistry(default_profile=default_profile, profiles=profiles, source=registry_path)


def _validate_profile(profile: ModelProfile, models_root: Path) -> None:
    if profile.max_model_len <= 0:
        raise ModelConfigError(
            f"profile {profile.profile_id}: max_model_len must be positive"
        )
    if not (0 < profile.gpu_memory_utilization <= 1):
        raise ModelConfigError(
            f"profile {profile.profile_id}: gpu_memory_utilization must be in (0, 1]"
        )
    if profile.minimum_free_vram_gib < 0:
        raise ModelConfigError(
            f"profile {profile.profile_id}: minimum_free_vram_gib must be >= 0"
        )
    if profile.model_path:
        _resolve_model_path(profile.model_id, profile.model_path, models_root)


def _models_dir(models_dir: str | Path | None = None) -> Path:
    raw = models_dir or os.environ.get("AI_PLATFORM_MODELS_DIR") or DEFAULT_MODELS_DIR
    return Path(raw).expanduser().resolve()


def _resolve_model_path(model_id: str, raw_path: str, models_root: Path) -> Path:
    if not model_id:
        raise ModelConfigError("model_id is required before resolving a model path")
    if raw_path:
        path = Path(raw_path).expanduser()
        if not path.is_absolute():
            path = models_root / path
    else:
        path = models_root / model_id
    resolved = path.resolve(strict=False)
    try:
        resolved.relative_to(models_root)
    except ValueError as exc:
        raise ModelConfigError(
            f"model path must stay inside {models_root}: {resolved}"
        ) from exc
    return resolved


def _override(
    overrides: Mapping[str, Any],
    name: str,
    env_name: str,
) -> Any:
    if name in overrides and overrides[name] not in (None, ""):
        return overrides[name]
    value = os.environ.get(env_name)
    return value if value not in (None, "") else None


def resolve_profile(
    profile_id: str | None = None,
    *,
    config_path: str | Path | None = None,
    models_dir: str | Path | None = None,
    registry: ModelRegistry | None = None,
    overrides: Mapping[str, Any] | None = None,
    ignore_env_model_id: bool = False,
    ignore_env_model_path: bool = False,
) -> ResolvedModel:
    registry = registry or load_registry(config_path, models_dir=models_dir)
    overrides = overrides or {}

    explicit_profile = profile_id or os.environ.get("MODEL_PROFILE") or ""
    model_id_override = _override(overrides, "model_id", "MODEL_ID")
    if ignore_env_model_id and not overrides.get("model_id"):
        model_id_override = None

    if explicit_profile:
        base = registry.get(explicit_profile)
    elif model_id_override and model_id_override != registry.get().model_id:
        base = registry.profiles.get("generic") or registry.get()
    else:
        base = registry.get()

    model_id = str(model_id_override or base.model_id).strip()
    if not model_id:
        raise ModelConfigError(
            "no model_id selected; set MODEL_ID, pass --model-id, or use a profile with model_id"
        )
    if not MODEL_ID_RE.match(model_id):
        raise ModelConfigError(
            f"invalid model_id: {model_id!r}; expected a Hugging Face repo such as org/name"
        )

    model_changed = model_id != base.model_id
    # A new model ID must get a new derived path. A stale MODEL_HOST_PATH from
    # the previous profile must not silently point the new model at old weights.
    explicit_path = overrides.get("model_path")
    vllm = base.vllm
    sglang = base.sglang
    if model_changed and not any(
        os.environ.get(name)
        for name in (
            "VLLM_TOOL_CALL_PARSER",
            "VLLM_REASONING_PARSER",
            "VLLM_LANGUAGE_MODEL_ONLY",
            "VLLM_EXTRA_ARGS_JSON",
            "SGLANG_TOOL_CALL_PARSER",
            "SGLANG_REASONING_PARSER",
            "SGLANG_EXTRA_ARGS_JSON",
        )
    ):
        # Do not apply Qwen-only parsers to an arbitrary --model-id.
        vllm = replace(vllm, tool_call_parser="", reasoning_parser="", language_model_only=False)
        sglang = replace(sglang, tool_call_parser="", reasoning_parser="")

    vllm = _apply_engine_overrides(vllm, "VLLM")
    sglang = _apply_engine_overrides(sglang, "SGLANG")
    if os.environ.get("SGLANG_MEM_FRACTION_STATIC"):
        sglang = replace(
            sglang,
            mem_fraction_static=_as_float(
                os.environ["SGLANG_MEM_FRACTION_STATIC"], name="SGLANG_MEM_FRACTION_STATIC"
            ),
        )

    revision = str(_override(overrides, "revision", "MODEL_REVISION") or base.revision).strip()
    served_name = str(
        _override(overrides, "served_model_name", "SERVED_MODEL_NAME")
        or base.served_model_name
        or model_id
    ).strip()
    engine = str(
        _override(overrides, "engine", "INFERENCE_ENGINE") or base.engine
    ).strip().lower()
    if engine not in ENGINES:
        raise ModelConfigError(f"engine must be one of {ENGINES}, got {engine!r}")

    max_model_len = _as_int(
        _override(overrides, "max_model_len", "MAX_MODEL_LEN") or base.max_model_len,
        name="max_model_len",
    )
    gpu_memory = _as_float(
        _override(overrides, "gpu_memory_utilization", "GPU_MEMORY_UTILIZATION")
        or base.gpu_memory_utilization,
        name="gpu_memory_utilization",
    )
    minimum_vram = _as_float(
        _override(overrides, "minimum_free_vram_gib", "MINIMUM_FREE_VRAM_GIB")
        or base.minimum_free_vram_gib,
        name="minimum_free_vram_gib",
    )
    text_only = _as_bool(
        _override(overrides, "text_only", "MODEL_TEXT_ONLY"),
        default=base.text_only,
    )
    trust_remote_code = _as_bool(
        _override(overrides, "trust_remote_code", "MODEL_TRUST_REMOTE_CODE"),
        default=base.trust_remote_code,
    )
    dtype = str(_override(overrides, "dtype", "MODEL_DTYPE") or base.dtype).strip()
    if not (0 < gpu_memory <= 1):
        raise ModelConfigError("gpu_memory_utilization must be in (0, 1]")
    if max_model_len <= 0:
        raise ModelConfigError("max_model_len must be positive")

    models_root = _models_dir(models_dir)
    if explicit_path:
        path_value = explicit_path
    elif model_changed:
        path_value = ""
    elif ignore_env_model_path:
        path_value = base.model_path
    else:
        env_host_path = os.environ.get("MODEL_HOST_PATH")
        env_model_id = os.environ.get("MODEL_ID")
        if env_host_path and env_model_id and env_model_id != model_id:
            env_host_path = None
        path_value = env_host_path or base.model_path
    host_path = _resolve_model_path(model_id, str(path_value or ""), models_root)
    subpath = host_path.relative_to(models_root).as_posix()

    profile = replace(
        base,
        model_id=model_id,
        revision=revision,
        served_model_name=served_name,
        engine=engine,
        max_model_len=max_model_len,
        gpu_memory_utilization=gpu_memory,
        minimum_free_vram_gib=minimum_vram,
        text_only=text_only,
        trust_remote_code=trust_remote_code,
        dtype=dtype,
        vllm=vllm,
        sglang=sglang,
    )
    return ResolvedModel(
        profile=profile,
        host_path=host_path,
        subpath=subpath,
        served_model_name=served_name,
        engine=engine,
        models_dir=models_root,
    )


def _apply_engine_overrides(engine: EngineProfile, prefix: str) -> EngineProfile:
    env = os.environ
    tool = env.get(f"{prefix}_TOOL_CALL_PARSER")
    reasoning = env.get(f"{prefix}_REASONING_PARSER")
    extra = env.get(f"{prefix}_EXTRA_ARGS_JSON")
    language_only = env.get(f"{prefix}_LANGUAGE_MODEL_ONLY")
    updated = engine
    if tool is not None:
        updated = replace(updated, tool_call_parser=tool.strip())
    if reasoning is not None:
        updated = replace(updated, reasoning_parser=reasoning.strip())
    if language_only is not None:
        updated = replace(updated, language_model_only=_as_bool(language_only))
    if extra is not None:
        try:
            parsed = json.loads(extra)
        except json.JSONDecodeError as exc:
            raise ModelConfigError(f"{prefix}_EXTRA_ARGS_JSON is not valid JSON: {exc}") from exc
        updated = replace(
            updated,
            extra_args=_string_list(parsed, name=f"{prefix}_EXTRA_ARGS_JSON"),
        )
    return updated


def format_env(resolved: ResolvedModel) -> str:
    lines = []
    for key, value in resolved.to_env().items():
        lines.append(f"export {key}={shlex.quote(value)}")
    return "\n".join(lines)


def format_k8s_env(resolved: ResolvedModel) -> str:
    lines = []
    for key, value in resolved.to_env(k8s=True).items():
        if "\n" in value or "\r" in value:
            raise ModelConfigError(f"environment value for {key} contains a newline")
        lines.append(f"{key}={value}")
    return "\n".join(lines)


def update_env_file(path: str | Path, values: Mapping[str, str]) -> None:
    """Update simple KEY=value assignments without sourcing the file."""
    env_path = Path(path).expanduser()
    if not env_path.exists():
        raise ModelConfigError(f"environment file does not exist: {env_path}")
    lines = env_path.read_text(encoding="utf-8").splitlines()
    pending = {key: str(value) for key, value in values.items()}
    for key, value in pending.items():
        if "\n" in value or "\r" in value:
            raise ModelConfigError(f"value for {key} contains a newline")
    output = []
    for line in lines:
        if line.lstrip().startswith("#") or "=" not in line:
            output.append(line)
            continue
        key = line.split("=", 1)[0].strip()
        if key in pending:
            output.append(f"{key}={pending.pop(key)}")
        else:
            output.append(line)
    output.extend(f"{key}={value}" for key, value in pending.items())
    env_path.write_text("\n".join(output) + "\n", encoding="utf-8")



def _add_common_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--config-file", help="model profile YAML")
    parser.add_argument("--models-dir", help="models root (default: AI_PLATFORM_MODELS_DIR)")
    parser.add_argument("--profile", help="profile_id from the registry")
    parser.add_argument("--model-id", help="Hugging Face repo override (org/name)")
    parser.add_argument("--revision", help="Hugging Face revision")
    parser.add_argument("--model-path", help="host model path override")
    parser.add_argument("--served-model-name", help="served model name")
    parser.add_argument("--engine", choices=ENGINES)
    parser.add_argument("--max-model-len", type=int)
    parser.add_argument("--gpu-memory-utilization", type=float)
    parser.add_argument("--dtype")
    parser.add_argument(
        "--trust-remote-code",
        action=argparse.BooleanOptionalAction,
        default=None,
    )
    parser.add_argument(
        "--text-only",
        action=argparse.BooleanOptionalAction,
        default=None,
    )
    parser.add_argument("--minimum-free-vram", type=float)


def _overrides_from_args(args: argparse.Namespace) -> dict[str, Any]:
    names = (
        "model_id",
        "revision",
        "model_path",
        "served_model_name",
        "engine",
        "max_model_len",
        "gpu_memory_utilization",
        "dtype",
        "trust_remote_code",
        "text_only",
        "minimum_free_vram",
    )
    overrides = {}
    for name in names:
        value = getattr(args, name, None)
        if value is None:
            continue
        key = "minimum_free_vram_gib" if name == "minimum_free_vram" else name
        overrides[key] = value
    return overrides


def _resolve_from_args(args: argparse.Namespace) -> ResolvedModel:
    profile_id = args.profile
    if args.model_id and not profile_id:
        # CLI --model-id wins over an exported MODEL_PROFILE.
        profile_id = "generic"
    return resolve_profile(
        profile_id=profile_id,
        config_path=args.config_file,
        models_dir=args.models_dir,
        overrides=_overrides_from_args(args),
        ignore_env_model_id=bool(profile_id and not args.model_id),
        ignore_env_model_path=bool(profile_id and not args.model_path),
    )


def _profile_to_dict(profile: ModelProfile) -> dict[str, Any]:
    return {
        "profile_id": profile.profile_id,
        "model_id": profile.model_id,
        "revision": profile.revision,
        "served_model_name": profile.served_model_name,
        "node_role": profile.node_role,
        "engine": profile.engine,
        "precision": profile.precision,
        "text_only": profile.text_only,
        "max_model_len": profile.max_model_len,
        "gpu_memory_utilization": profile.gpu_memory_utilization,
        "dtype": profile.dtype,
        "trust_remote_code": profile.trust_remote_code,
        "minimum_free_vram_gib": profile.minimum_free_vram_gib,
        "path": profile.model_path,
        "vllm": {
            "tool_call_parser": profile.vllm.tool_call_parser,
            "reasoning_parser": profile.vllm.reasoning_parser,
            "language_model_only": profile.vllm.language_model_only,
            "extra_args": list(profile.vllm.extra_args),
        },
        "sglang": {
            "tool_call_parser": profile.sglang.tool_call_parser,
            "reasoning_parser": profile.sglang.reasoning_parser,
            "extra_args": list(profile.sglang.extra_args),
            "mem_fraction_static": profile.sglang.mem_fraction_static,
        },
        "training": {
            "base_model_id": profile.training.base_model_id,
            "method": profile.training.method,
            "lora_r": profile.training.lora_r,
            "lora_alpha": profile.training.lora_alpha,
            "lora_dropout": profile.training.lora_dropout,
            "max_seq_length": profile.training.max_seq_length,
            "target_modules": profile.training.target_modules,
            "mlflow_experiment": profile.training.mlflow_experiment,
        },
        "evaluation": {
            "dataset": profile.evaluation.dataset,
            "metrics": list(profile.evaluation.metrics),
        },
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="modelctl",
        description="Resolve model profiles for download, serving, evaluation, and training.",
    )
    subparsers = parser.add_subparsers(dest="command")

    list_parser = subparsers.add_parser("list", help="list model profiles")
    list_parser.add_argument("--config-file")
    list_parser.add_argument("--models-dir")
    list_parser.add_argument("--json", action="store_true")

    show_parser = subparsers.add_parser("show", help="show a resolved profile")
    _add_common_arguments(show_parser)

    env_parser = subparsers.add_parser("env", help="print resolved environment")
    _add_common_arguments(env_parser)
    env_parser.add_argument(
        "--format",
        choices=("env", "k8s-env", "json"),
        default="env",
    )
    env_parser.add_argument("--k8s", action="store_true", help="container paths for Kubernetes")

    validate_parser = subparsers.add_parser("validate", help="validate a profile and path")
    _add_common_arguments(validate_parser)
    validate_parser.add_argument("--free-vram", type=float)

    select_parser = subparsers.add_parser("select", help="write the selected profile to an env file")
    _add_common_arguments(select_parser)
    select_parser.add_argument("--env-file", required=True, help="e.g. /etc/ai-platform/main-server.env")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if not args.command:
        parser.print_help()
        return 2

    try:
        if args.command == "list":
            registry = load_registry(args.config_file, models_dir=args.models_dir)
            rows = []
            for profile in registry.profiles.values():
                rows.append(_profile_to_dict(profile))
            if args.json:
                print(json.dumps({"default_profile": registry.default_profile, "profiles": rows}, indent=2))
            else:
                print(f"{'PROFILE':<18} {'ENGINE':<8} {'MODEL':<42} PATH")
                for profile in registry.profiles.values():
                    host_path = (
                        _resolve_model_path(profile.model_id, profile.model_path, _models_dir(args.models_dir))
                        if profile.model_id
                        else "-"
                    )
                    print(
                        f"{profile.profile_id:<18} {profile.engine:<8} "
                        f"{profile.model_id or '-':<42} {host_path}"
                    )
            return 0

        resolved = _resolve_from_args(args)
        if args.command == "show":
            payload = {
                "profile": _profile_to_dict(resolved.profile),
                "resolved": {
                    "model_id": resolved.profile.model_id,
                    "served_model_name": resolved.served_model_name,
                    "engine": resolved.engine,
                    "host_path": str(resolved.host_path),
                    "subpath": resolved.subpath,
                    "models_dir": str(resolved.models_dir),
                },
            }
            print(json.dumps(payload, indent=2))
            return 0

        if args.command == "env":
            if args.format == "json":
                values = resolved.to_env(k8s=args.k8s or False)
                values["MODEL_HOST_PATH"] = str(resolved.host_path)
                print(json.dumps(values, indent=2))
            elif args.format == "k8s-env":
                print(format_k8s_env(resolved))
            else:
                print(format_env(resolved))
            return 0

        if args.command == "select":
            values = {
                "MODEL_PROFILE": resolved.profile.profile_id,
                "MODEL_ID": resolved.profile.model_id
                if (args.model_id or resolved.profile.profile_id == "generic")
                else "",
                "MODEL_HOST_PATH": str(resolved.host_path) if args.model_path else "",
                "MODEL_PATH": "",
                "MODEL_REVISION": resolved.profile.revision if args.revision else "",
                "SERVED_MODEL_NAME": resolved.served_model_name,
                "INFERENCE_ENGINE": resolved.engine,
                "MAX_MODEL_LEN": str(resolved.profile.max_model_len),
                "GPU_MEMORY_UTILIZATION": _number_text(
                    resolved.profile.gpu_memory_utilization
                ),
                "MODEL_TEXT_ONLY": _bool_text(resolved.profile.text_only),
                "MODEL_TRUST_REMOTE_CODE": _bool_text(
                    resolved.profile.trust_remote_code
                ),
                "MINIMUM_FREE_VRAM_GIB": _number_text(
                    resolved.profile.minimum_free_vram_gib
                ),
            }
            update_env_file(args.env_file, values)
            print(
                f"selected profile={resolved.profile.profile_id} "
                f"model={resolved.profile.model_id} in {args.env_file}"
            )
            return 0

        if args.command == "validate":
            if args.free_vram is not None:
                if args.free_vram < resolved.profile.minimum_free_vram_gib:
                    raise ModelConfigError(
                        f"insufficient free VRAM: have {args.free_vram:g} GiB, "
                        f"need {resolved.profile.minimum_free_vram_gib:g} GiB"
                    )
            print(
                f"ok profile={resolved.profile.profile_id} "
                f"model={resolved.profile.model_id} path={resolved.host_path}"
            )
            return 0

        parser.error(f"unknown command: {args.command}")
        return 2
    except ModelConfigError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
