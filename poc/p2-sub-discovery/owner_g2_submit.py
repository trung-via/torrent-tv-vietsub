"""Owner-local G2 metadata or authorized release selection handoff for the existing HostOps interactive task.

Input is an owner-private JSON file; no film name, URL, or payload is printed.
Default submission only writes the existing inbox. Explicit cold metadata mode
uses the dedicated 9555 profile, never selection, library or TV actions.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

from owner_g2_inbox import enqueue_g2_metadata


def submit_private_file(owner_root: Path, request_file: Path) -> str:
    if (not request_file.is_absolute() or request_file.is_symlink()
            or not request_file.is_file() or not 0 < request_file.stat().st_size <= 8192):
        raise ValueError("G2_PRIVATE_INPUT_INVALID")
    return enqueue_g2_metadata(owner_root=owner_root,
                               request=json.loads(request_file.read_text(encoding="utf-8-sig")))


def run_private_cold_metadata(owner_root: Path, request_file: Path, profile: Path):
    """Explicit Owner-local V3 metadata entrypoint, separate from legacy inbox."""
    from owner_g2_inbox import _g2_request
    from owner_g2_discovery import discover_movie_batch

    if (not owner_root.is_absolute() or not owner_root.is_dir() or owner_root.is_symlink()
            or not request_file.is_absolute() or request_file.is_symlink()
            or not request_file.is_file() or not 0 < request_file.stat().st_size <= 8192):
        raise ValueError("G2_PRIVATE_INPUT_INVALID")
    payload = json.loads(request_file.read_text(encoding="utf-8-sig"))
    request_id = payload.get("request_id") if isinstance(payload, dict) else None
    queries = _g2_request(payload, request_id)
    if payload["schema"] != "TTV-OWNER-G2-METADATA-V1" or len(queries) != 1:
        raise ValueError("G2_METADATA_ONLY_REQUIRED")
    return discover_movie_batch(
        profile, queries, owner_root / "cold-metadata", source_url=payload["source_url"],
        authorized_source=payload["authorized_source"], owner_request_id=request_id,
        browser_port=9555, cold_metadata=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Owner-local G2 private request submission or explicit Cold metadata")
    parser.add_argument("--owner-root", required=True)
    parser.add_argument("--request-file", required=True)
    parser.add_argument("--cold-metadata-profile", help="Explicit dedicated 9555 profile; metadata only")
    args = parser.parse_args(argv)
    from owner_g2_support import _interactive_windows_session
    if (os.name != "nt" or not _interactive_windows_session()
            or any(os.environ.get(k, "").lower() == "true" for k in ("CI", "GITHUB_ACTIONS"))):
        print("OWNER_G2_SUBMIT_OWNER_CONTEXT_REQUIRED")
        return 1
    from agy_owner_warm_session import WarmSessionError
    try:
        if args.cold_metadata_profile:
            run_private_cold_metadata(Path(args.owner_root), Path(args.request_file),
                                      Path(args.cold_metadata_profile))
            print("OWNER_G2_COLD_METADATA_COMPLETE")
            return 0
        submit_private_file(Path(args.owner_root), Path(args.request_file))
    except (ValueError, OSError, TypeError, KeyError, AttributeError, WarmSessionError):
        print("OWNER_G2_SUBMIT_REVIEW_REQUIRED")
        return 1
    print("OWNER_G2_SUBMIT_ACCEPTED_NOT_RESULT")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
