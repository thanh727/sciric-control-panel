"""Authorize a read-only handoff for one CEE native release rollback."""

from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import sqlite3
import stat
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile


class ReleaseRegistry:
    """Open the existing authoritative registry without initialization or migration."""

    def __init__(self, directory):
        from cee.runtime import private_directory

        self.directory = private_directory(Path(directory))
        self.database = self.directory / "registry.sqlite"
        entry = self.database.lstat()
        if (not stat.S_ISREG(entry.st_mode) or entry.st_uid != os.getuid()
                or entry.st_mode & 0o077 or entry.st_nlink != 1):
            raise ValueError("CEE requires an existing private registry")

    @contextmanager
    def connection(self):
        with closing(sqlite3.connect(self.database.as_uri() + "?mode=ro", uri=True, timeout=10)) as db, db:
            db.execute("PRAGMA foreign_keys = ON")
            yield db


def select(db, registry, target, project, home, candidate):
    from cee import evolution, native_release, targets, upgrade
    from cee.store import digest, now, scope_key

    current = targets.status(db, target)
    spec = current.get("descriptor", {})
    if (not current["registered"] or current["removed"] or current["paused"]
            or spec.get("kind") != "owned" or not spec.get("source")
            or spec.get("project") != project or spec["scope"]["package"].lower() in {"cee", "cro"}):
        raise ValueError("the target does not admit a scoped rollback")

    name, previous_scope, planned, state, receipt = evolution.load_plan(db, candidate)
    stage, record = native_release.release_entry(db, candidate)
    if (name != target or planned["project"] != project or state != "validated"
            or stage != "native_verified" or receipt["scope"] != spec["scope"]):
        raise ValueError("the candidate is not the selected target's active native release")
    scope = scope_key(receipt["scope"])
    active = evolution.active_version(db, scope)
    if not active or active[:2] != (target, candidate):
        raise ValueError("the native release activation has changed")

    policy = record["policy"]
    native_release.validate_policy(policy)
    record_target = db.execute("SELECT target FROM evolution_native_releases WHERE candidate=?", (candidate,)).fetchone()
    if (record_target != (target,) or Path(policy["codex_home"]) != home
            or policy["package"] != spec["scope"]["package"] or policy["skill"] != spec["scope"]["skill"]
            or policy["marketplace"] == "sciric-unified-local"):
        raise ValueError("the native release is outside the selected profile")
    cli, desktop, _, source, _ = native_release.scope(policy)
    if not all(path.is_file() and os.access(path, os.X_OK) for path in (cli, desktop)):
        raise ValueError("the CEE CLI and Desktop release backends must be available")

    old_scope = json.loads(previous_scope)
    archive = registry.directory / "native-release" / candidate / "prior"
    area = registry.directory / "packages" / target
    before = upgrade.tree(archive)
    installed, manifest = upgrade.verify(upgrade.tree(source))
    if (native_release.digest_file_tree(before) != record["prior_tree"]
            or (installed["version"], manifest) != (record["version"], record["manifest"])
            or receipt["manifest"] != manifest or record["prior_version"] != old_scope["version"]):
        raise ValueError("the installed release or backup no longer matches its receipt")
    staged = upgrade.verify_stage(area, manifest)
    backup = upgrade._read_marker(area / "backups" / active[2] / "prior.json")
    if not backup:
        raise ValueError("the activation rollback checkpoint is missing")
    old_activation = json.loads(backup)
    if old_activation is not None:
        upgrade.verify_stage(area, old_activation["manifest"])

    approval = upgrade._attest(registry, "approve_rollback", receipt["scope"], staged, manifest, target)
    granted = db.execute(
        """SELECT e.identity FROM evidence e JOIN producers p ON p.id=e.actor
           LEFT JOIN producer_validity v ON v.actor=p.id
           WHERE e.scope=? AND e.kind='approve_rollback' AND e.basis='controlled'
             AND p.scope=e.scope AND p.role='owner' AND p.active=1
             AND (v.expires IS NULL OR v.expires>?)
             AND json(e.payload)=json(?) ORDER BY e.seq DESC LIMIT 1""",
        (scope, now(), json.dumps(approval)),
    ).fetchone()
    if not granted:
        raise ValueError("a current rollback approval for the exact release is required")
    current_config = native_release.config(home)
    if digest(current_config) != record["config"]:
        raise ValueError("Codex configuration changed since the native release")
    view = {"target": target, "project": project, "candidate": candidate, "package": policy["package"],
            "activeVersion": record["version"], "priorVersion": record["prior_version"],
            "revision": digest([str(registry.directory), active, current, record, granted, approval])}
    return view


@contextmanager
def core_runtime(bundle):
    # The pinned CEE runtime uses a namespace package for its native backend scripts.
    with TemporaryDirectory(prefix="sciric-cee-rollback-") as scratch, ZipFile(bundle) as archive:
        paths = [name for name in archive.namelist() if name.startswith("runtime/cee/")]
        archive.extractall(scratch, paths)
        root = str(Path(scratch) / "runtime/cee")
        sys.path.insert(0, root)
        try:
            yield
        finally:
            sys.path.remove(root)


def dispatch(state, home, target, project, candidate, *expected):
    from cee.runtime import private_directory
    from cee.store import SHA, identifier

    if (not all(identifier(value) for value in (target, project))
            or not SHA.fullmatch(candidate) or len(expected) > 1
            or expected and not SHA.fullmatch(expected[0])):
        raise ValueError("an exact scoped candidate is required")
    registry = ReleaseRegistry(state)
    home = private_directory(Path(home))
    with registry.connection() as db:
        db.execute("BEGIN")
        result = select(db, registry, target, project, home, candidate)
        if expected and result["revision"] != expected[0]:
            raise ValueError("the confirmed rollback selection has changed")
    return result


def main():
    bundle, *selection = sys.argv[1:]
    with core_runtime(bundle):
        print(json.dumps(dispatch(*selection)))


if __name__ == "__main__":
    main()
