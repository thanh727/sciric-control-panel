"""Read a bounded, authorized CEE version history without opening source files."""

from contextlib import closing
import importlib.util
import json
from pathlib import Path
import sys


LIMIT = 20
VERSION_LIMIT = 60


def account_bound(db, target, key, home):
    homes = db.execute(
        "SELECT DISTINCT home FROM native_topic_sources WHERE target=? AND scope=? LIMIT 2",
        (target, key),
    ).fetchall()
    if homes:
        return homes == [(str(home),)]
    scope = json.loads(key)
    row = db.execute(
        """SELECT n.record FROM evolution_activation a
           JOIN evolution_native_releases n ON n.candidate=a.candidate AND n.target=a.target
           WHERE a.target=? AND a.scope=? AND n.stage='native_verified' AND length(n.record)<=32768""",
        (target, key),
    ).fetchone()
    if not row:
        return False
    record = json.loads(row[0])
    policy = record.get("policy", {})
    skill = scope["package"] + ":" + scope["skill"]
    return (policy.get("codex_home") == str(home) and policy.get("package") == scope["package"]
            and policy.get("skill") == scope["skill"] and record.get("manifest") == scope["source_digest"]
            and record.get("version") == scope["version"] and verified_clients(record, "clients", scope["version"], skill))


def owner_grant(db, key, project):
    from cee.selective import opted_out
    from cee.store import now

    if opted_out(db, json.loads(key)):
        return False
    clock = now()
    return db.execute(
        """SELECT 1 FROM plugin_projects s
           JOIN plugin_grants g ON g.scope=s.scope AND g.project=s.project
           JOIN producers p ON p.id=g.actor AND p.scope=s.scope
           LEFT JOIN producer_validity v ON v.actor=p.id
           WHERE s.scope=? AND s.project=? AND g.active=1 AND g.expires>?
             AND p.active=1 AND p.role='owner' AND (v.expires IS NULL OR v.expires>?) LIMIT 1""",
        (key, project, clock, clock),
    ).fetchone() is not None


def exact_review(db, target, result):
    from cee.store import now, scope_key

    scope = result["scope"]
    return db.execute(
        """SELECT 1 FROM evidence e JOIN producers p ON p.id=e.actor AND p.scope=e.scope
           LEFT JOIN producer_validity v ON v.actor=p.id
           WHERE e.scope=? AND e.kind='accept_package' AND e.basis='controlled'
             AND p.role='reviewer' AND p.active=1 AND (v.expires IS NULL OR v.expires>?)
             AND json_extract(e.payload,'$.target')=? AND json_extract(e.payload,'$.manifest')=?
             AND json_extract(e.payload,'$.package')=? AND json_extract(e.payload,'$.version')=?
             AND EXISTS (SELECT 1 FROM json_each(e.payload,'$.gates') WHERE value='package_regression')
           LIMIT 1""",
        (scope_key(scope), now(), target, result["manifest"], scope["package"], scope["version"]),
    ).fetchone() is not None


def test_count(check, *, candidate):
    if not isinstance(check, dict) or type(check.get("tests")) is not int or not 1 <= check["tests"] <= 10_000:
        return None
    if candidate:
        passed = check.get("exit") == 0 and check.get("all_passed") is True
    else:
        passed = type(check.get("exit")) is int and check["exit"] != 0 and check.get("assertion_failure") is True
    return check["tests"] if passed else None


def valid_result(candidate, baseline, version, phase, result):
    from cee.store import SHA

    manifest = result.get("manifest")
    return (phase == "validated" and result.get("candidate") == candidate
            and isinstance(manifest, str) and SHA.fullmatch(manifest)
            and result.get("scope") == baseline | {"version": version, "source_digest": manifest})


def verified_clients(record, name, version, skill):
    clients = record.get(name, [])
    return (isinstance(clients, list) and len(clients) == 2
            and all(isinstance(client, dict) and client.get("version") == version and client.get("skill") == skill
                    for client in clients)
            and len({client.get("client") for client in clients if client.get("client")}) == 2)


def release_status(db, target, home, candidate, baseline, version, result):
    from cee.evolution import active_version
    from cee.store import scope_key

    row = db.execute(
        "SELECT stage,record FROM evolution_native_releases WHERE candidate=? AND target=? AND length(record)<=32768",
        (candidate, target),
    ).fetchone()
    if row:
        stage, raw = row
        release = json.loads(raw)
        policy = release.get("policy", {})
        if policy.get("codex_home") != str(home):
            return "candidate"
        if (release.get("manifest") == result["manifest"]
                and release.get("version") == version and release.get("prior_version") == baseline["version"]
                and policy.get("package") == result["scope"]["package"] and policy.get("skill") == result["scope"]["skill"]):
            skill = result["scope"]["package"] + ":" + result["scope"]["skill"]
            if stage == "rolled_back" and verified_clients(release, "rollback_clients", baseline["version"], skill):
                return "rolledBack"
            if stage == "native_verified" and verified_clients(release, "clients", version, skill):
                return "installed"
    key = scope_key(result["scope"])
    recorded = db.execute(
        "SELECT 1 FROM evolution_activation WHERE target=? AND candidate=? AND scope=?",
        (target, candidate, key),
    ).fetchone()
    active = active_version(db, key) if recorded else None
    if active and active[:2] == (target, candidate):
        return "activated"
    history = db.execute(
        """SELECT action FROM evolution_target_history WHERE target=?
             AND action IN ('activated','rolled_back') AND json_extract(detail,'$.candidate')=?
           ORDER BY seq DESC LIMIT 1""",
        (target, candidate),
    ).fetchone()
    return "ceeRolledBack" if history == ("rolled_back",) else "candidate"


def last_use(db, project, key, lesson, revision):
    row = db.execute(
        """SELECT c.at FROM guidance_applications a JOIN guidance_deliveries d ON d.id=a.delivery
           JOIN plugin_checkpoints c ON c.evidence=a.evidence AND c.session=d.session
             AND c.scope=d.scope AND c.project=d.project AND c.basis=d.basis
           WHERE d.scope=? AND d.project=? AND d.basis='observed' AND a.lesson=? AND a.revision=?
             AND c.event='guidance_applied' AND c.result='plugin_guidance_application_reported'
           ORDER BY c.at DESC LIMIT 1""",
        (key, project, lesson, revision),
    ).fetchone()
    return row[0] if row else None


def timeline(db, target, project, home, version=""):
    from cee import evolution, improvement, runtime, targets
    from cee.selective import opted_out
    from cee.store import SHA, identifier, scope_key

    selection = targets.status(db, target)
    spec = selection.get("descriptor", {})
    if spec.get("project") != project or selection.get("effective_mode") == "off" or opted_out(db, spec["scope"]):
        return {"availability": "off", "versions": [], "entries": [], "more": False}
    current = scope_key(spec["scope"])
    granted = runtime.admitted(db, spec)
    available_current = granted and account_bound(db, target, current, home)
    if version and not identifier(version):
        raise ValueError("select a recorded version")

    editions = db.execute(
        "SELECT scope FROM evolution_target_editions WHERE target=? ORDER BY scope LIMIT 31", (target,),
    ).fetchall()
    scopes = [current] if available_current else []
    for (key,) in editions[:30]:
        if key == current or not account_bound(db, target, key, home) or not owner_grant(db, key, project):
            continue
        parts = json.loads(key)
        if all(parts[name] == spec["scope"][name] for name in ("workspace", "package", "skill")):
            scopes.append(key)
    if not scopes:
        return {"availability": "accountUnverified" if granted else "noGrant",
                "versions": [], "entries": [], "more": False}
    versions = {json.loads(key)["version"] for key in scopes}
    slots = ", ".join("?" for _ in scopes)
    destinations = db.execute(
        f"""SELECT DISTINCT json_extract(payload,'$.target_version') AS version FROM improvement_plans
            WHERE scope IN ({slots}) AND basis IN ('observed','controlled') AND length(payload)<=16384
            ORDER BY version DESC LIMIT ?""",
        (*scopes, VERSION_LIMIT + 1),
    ).fetchall()
    versions.update(value for (value,) in destinations[:VERSION_LIMIT]
                    if identifier(value))
    # Proposals are indexed by exact scope. The candidate relation is restricted to the selected target.
    rows = db.execute(
        f"""SELECT i.id,i.scope,i.basis,i.payload,i.at,p.id,p.state,
                   CASE WHEN length(p.result)<=262144 THEN p.result END,p.at
            FROM improvement_plans i JOIN lessons l ON l.id=i.lesson AND l.scope=i.scope AND l.basis=i.basis
            LEFT JOIN evolution_plans p
              ON p.target=? AND p.scope=i.scope AND length(p.descriptor)<=262144
              AND json_extract(p.descriptor,'$.proposal')=i.id AND json_extract(p.descriptor,'$.project')=?
              AND json_extract(p.descriptor,'$.lesson')=i.lesson
              AND json_extract(p.descriptor,'$.revision')=json_extract(i.payload,'$.revision')
              AND json_extract(p.descriptor,'$.version')=json_extract(i.payload,'$.target_version')
            WHERE i.scope IN ({slots}) AND i.basis IN ('observed','controlled') AND length(i.payload)<=16384
              AND json_extract(i.payload,'$.lesson')=i.lesson
              AND (?='' OR json_extract(i.scope,'$.version')=? OR json_extract(i.payload,'$.target_version')=?)
            ORDER BY coalesce(p.at,i.at) DESC, coalesce(p.id,i.id) LIMIT ?""",
        (target, project, *scopes, version, version, version, LIMIT + 1),
    ).fetchall()
    entries = []
    for proposal_id, key, basis, encoded, proposed, candidate, phase, raw, planned in rows[:LIMIT]:
        proposal = json.loads(encoded)
        baseline = json.loads(key)
        improvement.validate(proposal)
        if proposal["target_digest"] != baseline["source_digest"]:
            continue
        destination, lesson, revision = (proposal[key] for key in ("target_version", "lesson", "revision"))
        versions.add(destination)
        state = {"planned": "planned", "running": "running", "failed": "failed"}.get(phase, "proposed")
        result = json.loads(raw) if raw else {}
        baseline_count, verified_count, reviewed, manifest = None, None, False, None
        if candidate and SHA.fullmatch(candidate) and valid_result(candidate, baseline, destination, phase, result):
            baseline_count = test_count(result.get("baseline_tests"), candidate=False)
            verified_count = test_count(result.get("candidate_tests"), candidate=True)
            reviewed = exact_review(db, target, result)
            state = release_status(db, target, home, candidate, baseline, destination, result)
            manifest = result["manifest"]
        entries.append({
            "id": candidate or proposal_id, "versionBefore": baseline["version"], "versionAfter": destination,
            "state": state, "at": planned or proposed, "lesson": lesson, "lessonRevision": revision,
            "problem": proposal["problem"], "change": proposal["change"], "basis": basis,
            "evidenceCount": len(set(proposal["evidence"])), "manifest": manifest, "reviewed": reviewed,
            "baselineTests": baseline_count, "candidateTests": verified_count,
            "lastReuse": last_use(db, project, key, lesson, revision),
        })
    def version_order(value):
        if len(value) <= 64 and evolution.VERS.fullmatch(value):
            return (True, evolution.version(value), value)
        return (False, (), value)

    return {"availability": "ready" if available_current else "historyOnly", "entries": entries,
            "more": len(rows) > LIMIT or len(editions) > 30 or len(destinations) > VERSION_LIMIT,
            "versions": sorted(versions, key=version_order, reverse=True)}


def main():
    bundle, state, home_path, target, project, version = sys.argv[1:]
    sys.path.insert(0, str(Path(bundle)) + "/runtime/cee")
    from cee.runtime import private_directory
    from cee.store import identifier

    if not all(identifier(value) for value in (target, project)):
        raise ValueError("select an exact CEE target and project")
    helper = importlib.util.spec_from_file_location("cee_lesson_preview", Path(__file__).with_name("cee-lesson-preview.py"))
    preview = importlib.util.module_from_spec(helper)
    helper.loader.exec_module(preview)
    home = private_directory(Path(home_path))
    with closing(preview.read_database(Path(state))) as db, db:
        db.execute("PRAGMA query_only=ON")
        db.execute("BEGIN")
        print(json.dumps(timeline(db, target, project, home, version)))


if __name__ == "__main__":
    main()
