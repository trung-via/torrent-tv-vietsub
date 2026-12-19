"""Bounded Antigravity quota metadata for the P2 worker; no prompts here.

The pinned movie HostOps script dispatches against older OwnerBridge releases,
so it cannot import a newly installed P2 helper. Preserve that contract.
This proof follows its exact account-local alias and bucket validation.
"""
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import tempfile

NEON = "gemini-4-neon-low"
SONNET = "claude-sonnet-5-5-medium"


def _quota_json(raw):
    def unique(pairs):
        obj = dict(pairs)
        if len(obj) != len(pairs):
            raise ValueError
        return obj
    return json.loads(raw, object_pairs_hook=unique)


def _quota_choice(models, usage, now):
    """Only the observed personal-CLI groups and exact aliases can route."""
    if usage["status"] != "SUCCESS" or usage["command"]["name"] != "usage":
        return None
    groups = usage["command"]["data"]["groups"]
    if type(groups) is not list:
        return None
    model_rows = [line.split("\t") for line in models.splitlines()]
    heading = "Models within this group: "

    def fractions(alias, label, display, name, prefix):
        if [row for row in model_rows if row[0] == alias] != [[alias, label]]:
            return None
        matched = []
        for group in groups:
            if not isinstance(group, dict):
                continue
            description = group.get("description")
            lists_model = (isinstance(description, str) and description.startswith(heading)
                           and display in description[len(heading):].split(", "))
            if group.get("name") == name or lists_model:
                matched.append((group, lists_model))
        if len(matched) != 1 or not matched[0][1] or matched[0][0].get("name") != name:
            return None
        bucket_keys = {prefix + "-weekly": "weekly", prefix + "-5h": "5h"}
        try:
            bucket_rows = matched[0][0]["buckets"]
            if (type(bucket_rows) is not list or len(bucket_rows) != 2
                    or {row["id"]: row["window"] for row in bucket_rows} != bucket_keys):
                return None
            values = []
            for bucket in bucket_rows:
                value = bucket["remaining_fraction"]
                if type(value) not in (int, float) or not 0 <= value <= 1:
                    return None
                reset = bucket.get("reset_time")
                if reset is not None or value == 0:
                    if type(reset) is not str:
                        return None
                    reset_at = datetime.fromisoformat(reset.replace("Z", "+00:00"))
                    if reset_at.tzinfo is None or reset_at <= now:
                        return None
                values.append(value)
            return values
        except (ValueError, TypeError, KeyError, AttributeError):
            return None

    primary = fractions(NEON, "Gemini Neon (Low)", "Gemini Neon", "Gemini Models", "gemini")
    if primary is None:
        return None
    if 0 not in primary:
        return NEON
    alternate = fractions(SONNET, "Claude Sonnet 5.5 (Medium)", "Claude Sonnet 5.5",
                          "Claude and GPT models", "3p")
    if alternate is None:
        return "PRIMARY_EXHAUSTED_ALTERNATE_UNVERIFIED"
    return "BOTH_EXHAUSTED" if 0 in alternate else SONNET


def quota_choice(context, *, runner=subprocess.run, now=None):
    def metadata(cwd, *args):
        context.validate()
        out = runner([context.cli, "--settings", str(context.settings), *args],
                     cwd=cwd, env=context.env,
                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL, timeout=8, check=False)
        if out.returncode != 0 or not 0 < len(out.stdout) <= 65536:
            raise ValueError
        return out.stdout.decode("utf-8-sig")

    try:
        # Same fresh, empty temp CWD class as the gateway's per-window
        # subprocesses. Do not share a mutable work directory with parallel
        # translator processes; the immutable absolute settings file is shared.
        with tempfile.TemporaryDirectory(prefix="ttv-agy-") as isolated:
            cwd = Path(isolated)
            models = metadata(cwd, "models")
            usage = _quota_json(metadata(cwd, "usage", "--json"))
            return _quota_choice(models, usage, now or datetime.now(timezone.utc))
    except (OSError, subprocess.TimeoutExpired, ValueError, TypeError,
            KeyError, AttributeError, RecursionError):
        return None
