import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'ros_ws'))
from flutter_demo_runtime import ProcessTree


@pytest.mark.skipif(os.name != 'posix', reason='ProcessTree uses Linux /proc')
def test_process_tree_signals_root_and_descendants():
    child_script = "import subprocess,sys,time; subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)']); time.sleep(30)"
    root = subprocess.Popen(
        [sys.executable, '-c', child_script], start_new_session=True)
    tree = ProcessTree()
    try:
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            tree.remember([root.pid])
            if len(tree.tokens) >= 2:
                break
            time.sleep(0.02)
        assert len(tree.tokens) >= 2

        tree.send(signal.SIGTERM)
        deadline = time.monotonic() + 3
        while tree.alive() and time.monotonic() < deadline:
            time.sleep(0.02)
        if tree.alive():
            tree.send(signal.SIGKILL)
        root.wait(timeout=2)
        assert not tree.alive()
    finally:
        if root.poll() is None:
            tree.send(signal.SIGKILL)
            root.wait(timeout=2)
