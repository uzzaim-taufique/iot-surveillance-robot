"""Small, dependency-free pose-monitor runtime configuration helpers."""


def select_inference_device(requested: str, cuda_available: bool) -> str:
    """Resolve auto/CPU/CUDA selection and reject unavailable forced CUDA."""
    requested = requested.strip().lower()
    if requested not in ("auto", "cpu", "cuda"):
        raise ValueError("POSE_DEVICE must be auto, cpu, or cuda.")
    if requested == "cuda" and not cuda_available:
        raise ValueError("POSE_DEVICE=cuda was requested but CUDA is unavailable.")
    if requested == "auto":
        return "cuda" if cuda_available else "cpu"
    return requested
