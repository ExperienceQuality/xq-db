import subprocess
import sys
from pathlib import Path


def publish() -> None:
    """Build wheel + sdist into dist/ (org python-publish.yml contract)."""
    dist = Path("dist")
    if dist.exists():
        for child in dist.iterdir():
            child.unlink()
    # Workspace members default to the repo-root dist/; publish workflow expects cwd/dist/.
    completed = subprocess.run(["uv", "build", "--out-dir", "dist"], check=False)
    if completed.returncode != 0:
        sys.exit(completed.returncode)
    if not dist.is_dir() or not any(dist.iterdir()):
        print("ci-publish: no files under dist/", file=sys.stderr)
        sys.exit(1)