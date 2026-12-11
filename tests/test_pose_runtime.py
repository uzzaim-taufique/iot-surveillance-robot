import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ros_ws"))
from pose_runtime import select_inference_device


@pytest.mark.parametrize(
    ("requested", "cuda_available", "expected"),
    [
        ("auto", True, "cuda"),
        ("auto", False, "cpu"),
        ("cpu", True, "cpu"),
        ("cuda", True, "cuda"),
        (" CUDA ", True, "cuda"),
    ],
)
def test_device_selection(requested, cuda_available, expected):
    assert select_inference_device(requested, cuda_available) == expected


def test_forced_cuda_requires_cuda():
    with pytest.raises(ValueError, match="CUDA is unavailable"):
        select_inference_device("cuda", False)


def test_invalid_device_is_rejected():
    with pytest.raises(ValueError, match="auto, cpu, or cuda"):
        select_inference_device("gpu", True)
