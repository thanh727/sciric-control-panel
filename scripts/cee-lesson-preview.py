"""Preview bounded CEE lessons from one verified account and native topic."""

from contextlib import closing
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys


def authorized_scope(db, target, project):
    from cee import runtime, targets, topics

    selection = targets.status(db, target)
    if not selection["registered"] or selection["descriptor"]["project"] != project:
        raise ValueError("the selected target does not belong to the project")
    scope, actual_project = topics.current(db, target)
    if actual_project != project or not runtime.admitted(db, selection["descriptor"]):
        raise ValueError("the selected project has no current owner grant")
    return scope


def topic_choices(db, target, project, home):
    scope = authorized_scope(db, target, project)
    return [{"id": thread, "updated": updated, "archived": bool(archived)} for thread, updated, archived in db.execute(
        """SELECT j.thread, j.updated, j.archived
           FROM native_topic_sources n JOIN native_topic_jobs j
             ON j.target=n.target AND j.workspace=n.workspace
           WHERE n.target=? AND n.scope=? AND n.home=?
           GROUP BY j.thread HAVING COUNT(*) = 1
           ORDER BY j.updated DESC, j.thread LIMIT 40""",
        (target, scope, str(home)),
    )]


def topic_binding(db, target, project, home, thread):
    scope = authorized_scope(db, target, project)
    bindings = db.execute(
        """SELECT n.workspace, j.session FROM native_topic_sources n
           JOIN native_topic_jobs j ON j.target=n.target AND j.workspace=n.workspace
           WHERE n.target=? AND n.scope=? AND n.home=? AND j.thread=? LIMIT 2""",
        (target, scope, str(home), thread),
    ).fetchall()
    if len(bindings) != 1:
        raise ValueError("CEE has no unambiguous registered source for the selected topic")
    return scope, *bindings[0]


def preview(db, target, project, scope, session):
    """Return observed, independently verified lessons from the exact topic scope."""
    rows = db.execute(
        """WITH admitted_source AS (
               SELECT x.evidence FROM evolution_experience x
               JOIN evolution_topics t ON t.target=x.target AND t.id=x.topic AND t.branch=x.branch
               JOIN plugin_checkpoints c ON c.evidence=x.evidence
               WHERE t.target=? AND t.project=? AND t.scope=? AND t.session=?
                 AND c.project=t.project AND c.scope=t.scope AND c.session=t.session AND c.basis='observed'
                 AND x.pending=0
           )
           SELECT l.id, l.revision, json_extract(l.proposal,'$.guidance') FROM lessons l
           WHERE l.scope=? AND l.basis='observed' AND l.state IN ('validated','approved')
             AND (l.state='approved' OR l.kind NOT IN ('owner_policy','owner_preference'))
             AND length(l.proposal)<=16384
             AND EXISTS (SELECT 1 FROM lesson_sources s WHERE s.lesson=l.id)
             AND NOT EXISTS (SELECT 1 FROM lesson_sources s WHERE s.lesson=l.id
                             AND NOT EXISTS (SELECT 1 FROM admitted_source a WHERE a.evidence=s.evidence))
           ORDER BY l.updated DESC, l.id LIMIT 21""",
        (target, project, scope, session, scope),
    ).fetchall()
    lessons = []
    for identity, revision, guidance in rows[:20]:
        if isinstance(guidance, str) and guidance.strip() and len(guidance) <= 2048:
            lessons.append({"id": identity, "revision": revision, "guidance": guidance})
    return {"lessons": lessons, "more": len(rows) > 20}


def semantic_progress(db, target, project, home, thread, directory=None):
    """Return checkpoint metadata for an exact account, topic and target."""
    from cee import semantic
    from cee.store import now, scope_key

    try:
        key, workspace, session = topic_binding(db, target, project, home, thread)
    except ValueError:
        return {"state": "unavailable"}
    selected = db.execute(
        """SELECT t.id,t.pending,c.run,c.analyzed_at FROM semantic_topics t
           LEFT JOIN semantic_target_checkpoints c ON c.topic=t.id AND c.target=? AND c.scope=?
           WHERE t.workspace=? AND t.thread=? AND t.session=?""",
        (target, key, workspace, thread, session),
    ).fetchone()
    if not selected:
        return {"state": "notStarted"}
    topic, pending, checkpoint, analyzed_at = selected
    recent = None if pending else db.execute(
        """SELECT r.id FROM semantic_runs r
           WHERE r.topic=? AND r.updated>=?
             AND (r.state IN ('visible_complete','no_new_context','abandoned')
                  OR (r.mode='visible' AND r.state='pending'))
             AND length(r.scopes)<=65536
             AND EXISTS (SELECT 1 FROM json_each(r.scopes) s WHERE s.key=?
                          AND json_extract(s.value,'$.scope')=? AND json_extract(s.value,'$.project')=?
                          AND json_extract(s.value,'$.home')=?)
           ORDER BY r.updated DESC,r.rowid DESC LIMIT 1""",
        (topic, analyzed_at or "", target, key, project, str(home)),
    ).fetchone()
    reference = pending or (recent[0] if recent else checkpoint)
    if not reference:
        return {"state": "notStarted"}
    row = db.execute(
        """SELECT mode,state,scopes,updated,json_array_length(plan),json_extract(position,'$.index'),
                  pending IS NOT NULL,json_extract(pending,'$.id') FROM semantic_runs WHERE topic=? AND id=?""",
        (topic, reference),
    ).fetchone()
    if not row:
        raise ValueError("the CEE checkpoint no longer matches its topic")
    mode, state, encoded, updated, planned, processed, issued, batch = row
    if not isinstance(encoded, str) or len(encoded) > 65536:
        raise ValueError("invalid checkpoint scope")
    routes = json.loads(encoded)
    route = routes.get(target, {})
    if (not route or route.get("project") != project or route.get("home") != str(home)
            or not isinstance(route.get("scope"), dict) or scope_key(route["scope"]) != key
            or state == "pending" and
            (set(routes) != {target} or semantic.admitted_routes(db, workspace).get(target) != route)):
        return {"state": "otherScope"}
    if (mode not in {"incremental", "retrospective", "visible"}
            or state not in {"pending", "complete", "visible_complete", "no_new_context", "abandoned"}
            or type(planned) is not int or type(processed) is not int or not 0 <= processed <= planned):
        raise ValueError("invalid checkpoint status")

    windows = db.execute("SELECT count(*) FROM semantic_windows WHERE run=?", (reference,)).fetchone()[0]
    findings, linked = db.execute(
        """SELECT count(*),coalesce(sum(json_extract(fact,'$.independently_validated')=1),0)
           FROM semantic_findings WHERE topic=? AND target=? AND scope=? AND at<=?""",
        (topic, target, key, now()),
    ).fetchone()
    dispatch_pending = False
    if directory is not None and state == "pending" and mode != "visible" and isinstance(batch, str):
        if re.fullmatch(r"[0-9a-f]{64}", batch):
            try:
                (directory / f".panel-assessment-{batch}").lstat()
                dispatch_pending = True
            except FileNotFoundError:
                pass
    return {"state": state, "mode": mode, "plannedTurns": planned, "processedTurns": processed,
            "run": reference if state == "pending" and mode != "visible" else None,
            "assessmentUnresolved": dispatch_pending,
            "windows": windows, "windowIssued": bool(issued), "updated": updated,
            "lastCompletedAt": analyzed_at, "topicFindings": findings, "topicValidatedLinks": linked}


def read_database(state):
    from cee import runtime

    database = runtime.private_directory(state) / "registry.sqlite"
    info = database.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
            or info.st_mode & 0o077 or info.st_nlink != 1):
        raise ValueError("expected a private CEE registry")
    return sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=5)


def main():
    bundle, state, home, backend, target, project, thread, *action = sys.argv[1:]
    sys.path.insert(0, str(Path(bundle)) + "/runtime/cee")
    from cee import runtime, semantic
    from cee.store import identifier
    from cee.topic_history import RPC

    if not all(identifier(value) for value in (target, project)):
        raise ValueError("select one registered target and native topic")
    home = runtime.private_directory(Path(home))
    if action == ["--list"]:
        with closing(read_database(Path(state))) as db, db:
            db.execute("BEGIN")
            print(json.dumps(topic_choices(db, target, project, home)))
        return
    if action == ["--progress"] and identifier(thread):
        directory = runtime.private_directory(Path(state))
        with closing(read_database(directory)) as db, db:
            db.execute("PRAGMA query_only=ON")
            db.execute("BEGIN")
            print(json.dumps(semantic_progress(db, target, project, home, thread, directory)))
        return
    assess = (len(action) == 5 and action[0] == "--assess" and identifier(action[1])
              and re.fullmatch(r"[0-9]{1,12}", action[2]))
    if (action not in ([], ["--start"], ["--start", "--full"]) and not assess) or not identifier(thread):
        raise ValueError("select one registered target and native topic")
    state = Path(state)
    with closing(read_database(state)) as db, db:
        db.execute("BEGIN")
        before = topic_binding(db, target, project, home, thread)
    scope, workspace, expected_session = before
    work = Path(workspace)
    if not work.is_absolute() or work.resolve(strict=True) != work or not work.is_dir():
        raise ValueError("the registered workspace is unavailable")
    if action:
        from cee.registry import Registry

        selected = semantic.TopicSelection(project, scope, home, expected_session, Path(backend))
        registry = Registry(state)
        if assess:
            from runpy import run_path

            operation = run_path(str(Path(__file__).with_name("cee-isolated-assessment.py")))["assess"]
            result = operation(registry, action[1], (selected, target, work, thread), *action[3:],
                               windows=int(action[2]))
        else:
            result = semantic.start(registry, work, thread, target=target, full="--full" in action, selection=selected)
        print(json.dumps(result))
        return
    with RPC(Path(backend), work, home) as rpc:
        semantic.initialize(rpc)
        visible = semantic.verified_topic(rpc, workspace, thread)
        if (visible.get("sessionId") or visible["id"]) != expected_session:
            raise ValueError("the visible topic has a different session")
    with closing(read_database(state)) as db, db:
        db.execute("BEGIN")
        if topic_binding(db, target, project, home, thread) != before:
            raise ValueError("CEE scope or permission changed")
        result = preview(db, target, project, scope, expected_session)
    print(json.dumps(result, ensure_ascii=True))


if __name__ == "__main__":
    main()
