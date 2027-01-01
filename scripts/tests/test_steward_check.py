"""`steward_check` hands a non-maintainer two things: a verdict and a sample.

Both have a way of going wrong quietly. A verdict that exits 0 on an
uncheckable machine tells a steward "all good" when nothing was checked, and a
sample that keeps one real path turns a helpful bug report into a privacy leak
in a public issue. Each test here pins one of those.
"""
import json

import pytest

import agent_watch
import steward_check


# Fake PII planted in the synthetic sessions below. Every one of these must be
# gone from anything the tool offers a steward to attach to an issue.
SECRETS = [
    "steward@example.com",
    "/Users/steward",
    "sk-ABCDEFGH12345678901234",
    "019f6851-7ec4-7ef0-97d3-03f3eee38755",
    "192.168.1.44",
]


def _grok_session(tmp_path, extra_key=True):
    """A grok session directory with PII in every value-bearing position."""
    d = tmp_path / "sessions" / "%2FUsers%2Fsteward%2Fsecret" / SECRETS[3]
    d.mkdir(parents=True)
    records = [
        {"type": "user", "prompt_index": 0,
         "content": [{"type": "text", "text": "mail steward@example.com from 192.168.1.44"}]},
        {"type": "assistant", "content": "ok",
         "tool_calls": [{"id": "call-1", "name": "read_file",
                         "arguments": '{"target_file":"/Users/steward/secret/a.py"}'}]},
        {"type": "tool_result", "content": "sk-ABCDEFGH12345678901234", "tool_call_id": "call-1"},
    ]
    if extra_key:
        records.append({"type": "brand_new_record",
                        "payload": {"who": "steward@example.com", "path": "/Users/steward/secret"}})
    (d / "chat_history.jsonl").write_text(
        "".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    (d / "summary.json").write_text(json.dumps({
        "info": {"id": SECRETS[3], "cwd": "/Users/steward/secret"},
        "generated_title": "work for steward@example.com",
        "created_at": "2026-07-31T10:13:27.574131Z",
        "current_model_id": "grok-4.5",
        "num_chat_messages": 4,
        "brand_new_summary_key": "/Users/steward/secret",
    }), encoding="utf-8")
    return d / "chat_history.jsonl"


def _fx_session(tmp_path, model="demo/model", name="session-1", sidecar_extra=None):
    """An fx checkpoint plus the sibling session sidecar the monitor fingerprints."""
    d = tmp_path / "fx" / name
    d.mkdir(parents=True)
    (d / "checkpoint.json").write_text(json.dumps({
        "schema_version": 3,
        "session_id": "019f6851-7ec4-7ef0-97d3-03f3eee38755",
        "state": {"history": []},
    }), encoding="utf-8")
    sidecar = {
        "schema_version": 3,
        "storage_format": "event_log_v1",
        "workspace_root": "/Users/steward/secret",
        "log_generation": "generation",
        "last_event_seq": 7,
        "event_log_bytes": 4096,
        "event_log_stat_fingerprint": "fingerprint",
        "generation_base_seq": 1,
        "generation_base_bytes": 512,
        "checkpoint_seq": 7,
        "checkpoint_sha256": "checkpoint-hash",
        "preferences": {"model": model},
    }
    sidecar.update(sidecar_extra or {})
    (d / "session.json").write_text(json.dumps(sidecar), encoding="utf-8")
    return d / "checkpoint.json"


# --------------------------------------------------------------------------
# Redaction
# --------------------------------------------------------------------------


def test_leak_scanner_actually_fires():
    # Positive control. Without this, an empty leak list proves nothing: a
    # scanner that matches nothing would pass every other test in this file.
    for secret in SECRETS:
        assert steward_check._redaction_leaks(f'{{"k":"{secret}"}}'), secret


def test_harvested_sample_keeps_no_real_values(tmp_path):
    transcript = _grok_session(tmp_path)
    wanted = {("brand_new_record", "payload"), ("summary", "brand_new_summary_key")}
    records = steward_check._collect_drifting_records(
        "grok", [transcript], wanted, {"brand_new_record"}, max_records=20)
    assert records, "the drifting record must be harvested at all"

    sidecar_obj, _err = agent_watch._read_json_object(transcript.parent / "summary.json")
    sidecar = steward_check._redact_records("grok", [sidecar_obj])[0]

    out = tmp_path / "sample"
    path, leaks = steward_check._write_redacted_sample("grok", records, sidecar, out)
    assert leaks == []
    assert path is not None

    written = "".join(p.read_text(encoding="utf-8") for p in sorted(out.iterdir()))
    for secret in SECRETS:
        assert secret not in written, f"{secret} survived redaction"
    assert steward_check._redaction_leaks(written) == []
    # Structure survives -- an all-placeholder file still has to be useful.
    assert "brand_new_record" in written
    assert "brand_new_summary_key" in written


def test_codex_sample_keeps_fixed_context_and_excludes_instance_keys(tmp_path):
    instance = "mcp_app_state_01234567-89ab-cdef-0123-456789abcdef"
    transcript = tmp_path / "session.jsonl"
    transcript.write_text(json.dumps({"type": "world_state", "payload": {"state": {"additional_context": {
        instance: ["private app state"], "plugin_suggestion_connected": ["private suggestion"],
    }}}}) + "\n")
    wanted = {("world_state.payload.state.additional_context", "plugin_suggestion_connected")}
    records = steward_check._collect_drifting_records("codex", [transcript], wanted, set(), 1)

    path, leaks = steward_check._write_redacted_sample("codex", records, None, tmp_path / "sample")

    assert leaks == [] and path is not None
    written = path.read_text()
    assert "plugin_suggestion_connected" in written
    assert instance not in written and "private suggestion" not in written


def test_fx_sidecar_drift_writes_redacted_session_json(tmp_path, capsys):
    checkpoint = _fx_session(tmp_path)
    result = _result(
        verified_version="0.0.5",
        installed={"argv": ["fx", "--version"], "parsed_version": "0.0.7", "stderr": ""},
        weekly={"local_schema": {"file": str(checkpoint), "sampled_files": [str(checkpoint)]}},
        evidence={
            "schema_matches_baseline": False,
            "schema_diff": {"unknown_types": [],
                            "unknown_keys": {"session": ["checkpoint_seq"]},
                            "missing_types": []},
        },
    )

    code = steward_check._report("fx", result, tmp_path / "out")

    assert code == steward_check.EXIT_DRIFT
    sample = tmp_path / "out" / "redacted-sample" / "session.json"
    assert sample.exists()
    written = sample.read_text(encoding="utf-8")
    assert "checkpoint_seq" in written
    assert "demo/model" in written
    assert "/Users/steward" not in written
    assert steward_check._redaction_leaks(written) == []
    assert "A redacted sample was written" in capsys.readouterr().out
    issue = (tmp_path / "out" / "issue.md").read_text(encoding="utf-8")
    assert str(sample) not in issue
    assert "/Users/steward" not in issue
    assert "session.json" in issue
    assert "structural discriminators (`type`, `role`, `subtype`, `model`) remain" in issue


def test_fx_sidecar_export_uses_the_sample_that_contains_the_reported_drift(tmp_path):
    first = _fx_session(tmp_path, name="session-1")
    drifted = _fx_session(
        tmp_path,
        name="session-2",
        sidecar_extra={"brand_new_manifest_key": "/Users/steward/secret"},
    )
    result = _result(
        verified_version="0.0.5",
        installed={"argv": ["fx", "--version"], "parsed_version": "0.0.7", "stderr": ""},
        weekly={"local_schema": {
            "file": str(first),
            "sampled_files": [str(first), str(drifted)],
        }},
        evidence={
            "schema_matches_baseline": False,
            "schema_diff": {
                "unknown_types": [],
                "unknown_keys": {"session": ["brand_new_manifest_key"]},
                "missing_types": [],
            },
        },
    )

    code = steward_check._report("fx", result, tmp_path / "out")

    assert code == steward_check.EXIT_DRIFT
    written = (tmp_path / "out" / "redacted-sample" / "session.json").read_text(
        encoding="utf-8"
    )
    assert "brand_new_manifest_key" in written
    assert "/Users/steward" not in written


def test_fx_v007_sidecar_keys_are_covered_by_the_committed_baseline(tmp_path):
    checkpoint = _fx_session(tmp_path)
    observed = agent_watch._fx_checkpoint_schema_fingerprint(checkpoint)
    baseline = agent_watch._fx_checkpoint_schema_fingerprint(
        steward_check.REPO / "Resources/Fixtures/stage0/agents/fx/small/checkpoint.json"
    )

    diff = agent_watch._schema_diff(
        observed_type_keys=observed["type_keys"],
        baseline_type_keys=baseline["type_keys"],
        observed_event_count=sum(observed["type_counts"].values()),
    )

    assert diff["unknown_types"] == []
    assert diff["unknown_keys"] == {}


def test_fx_sidecar_sample_is_withheld_when_structural_value_contains_pii(tmp_path, capsys):
    checkpoint = _fx_session(tmp_path, model="steward@example.com")
    result = _result(
        installed={"argv": ["fx", "--version"], "parsed_version": "0.0.7", "stderr": ""},
        weekly={"local_schema": {"file": str(checkpoint), "sampled_files": [str(checkpoint)]}},
        evidence={
            "schema_matches_baseline": False,
            "schema_diff": {"unknown_types": [],
                            "unknown_keys": {"session": ["checkpoint_seq"]},
                            "missing_types": []},
        },
    )

    code = steward_check._report("fx", result, tmp_path / "out")

    assert code == steward_check.EXIT_DRIFT
    sample_dir = tmp_path / "out" / "redacted-sample"
    assert not sample_dir.exists() or not list(sample_dir.iterdir())
    assert "sample was NOT written" in capsys.readouterr().out


def test_sample_is_withheld_when_something_survives(tmp_path):
    # Redaction is not the only defence: if a future agent's shape defeats it,
    # the tool must hand over nothing rather than something almost-clean.
    out = tmp_path / "sample"
    path, leaks = steward_check._write_redacted_sample(
        "grok", [{"type": "x", "model": "who@example.com"}], None, out)
    assert path is None
    assert leaks == ["an email address"]
    assert not out.exists() or not list(out.iterdir())


# --------------------------------------------------------------------------
# Verdicts and exit codes
# --------------------------------------------------------------------------


def _result(**over):
    base = {
        "verified_version": "1.0.4",
        "installed": {"argv": ["grok", "--version"], "parsed_version": "1.0.4", "stderr": ""},
        "upstream": {"parsed_version": "1.0.4"},
        "weekly": {"local_schema": {"file": "/x/chat_history.jsonl",
                                    "sampled_files": ["/x/chat_history.jsonl"] * 5}},
        "evidence": {
            "schema_matches_baseline": True,
            "schema_diff": {},
            "sample_freshness": {"is_stale": False},
        },
    }
    base.update(over)
    return base


def test_clean_run_says_all_good_and_exits_zero(tmp_path, capsys):
    code = steward_check._report("grok", _result(), tmp_path)
    out = capsys.readouterr().out
    assert code == steward_check.EXIT_OK == 0
    assert "All good: grok format matches the baseline (5 sessions sampled)" in out
    assert "1.0.4" in out


def test_clean_run_on_a_newer_cli_suggests_a_version_bump(tmp_path, capsys):
    result = _result(installed={"argv": ["grok", "--version"], "parsed_version": "1.1.0", "stderr": ""})
    code = steward_check._report("grok", result, tmp_path)
    out = capsys.readouterr().out
    assert code == 0
    assert "newer than the verified" in out
    assert "matrix entry can be bumped" in out


def test_clean_but_stale_run_cannot_claim_health(tmp_path, capsys):
    result = _result(
        verified_version="0.0.5",
        installed={"argv": ["fx", "--version"], "parsed_version": "0.0.7", "stderr": ""},
        evidence={
            "schema_matches_baseline": True,
            "schema_diff": {},
            "sample_freshness": {"is_stale": True, "stale_reason": "sample_predates_cli"},
        },
    )

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "sample is stale" in out
    assert "does not verify the CLI version now installed" in out
    assert "All good" not in out
    assert "matrix entry can be bumped" not in out


def test_clean_but_thin_scope_none_run_cannot_claim_health(tmp_path, capsys):
    result = _result(
        verified_version="0.0.7",
        installed={"argv": ["fx", "--version"], "parsed_version": "0.0.8", "stderr": ""},
        compatibility={
            "verdict": "blocked_thin_sample",
            "scope": "none",
            "blockers": ["sample_coverage_too_thin", "no_real_session_driver_configured"],
        },
    )

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "sample exercised too little of the known format" in out
    assert "All good" not in out
    assert "matrix entry can be bumped" not in out


def test_clean_match_with_failed_discovery_contract_cannot_claim_health(tmp_path, capsys):
    result = _result(weekly={
        "local_schema": {"file": "/x/checkpoint.json", "sampled_files": ["/x/checkpoint.json"]},
        "discovery_path_contract": {"ok": False, "error": "path_mismatch"},
    })

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "discovery contract did not pass (path_mismatch)" in out
    assert "All good" not in out


def test_clean_match_with_scope_none_cannot_claim_health(tmp_path, capsys):
    result = _result(compatibility={
        "verdict": "blocked_no_fresh_evidence",
        "scope": "none",
        "blockers": ["no_real_session_driver_configured"],
    })

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "blocked_no_fresh_evidence with no verified support scope" in out
    assert "All good" not in out


def test_clean_match_with_legacy_thin_schema_diff_cannot_claim_health(tmp_path, capsys):
    result = _result(evidence={
        "schema_matches_baseline": True,
        "schema_diff": {
            "coverage_ratio": 0.1,
            "observed_event_count": 2,
            "unknown_only_is_empty": True,
        },
        "sample_freshness": {"is_stale": False},
    })

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "sample exercised too little of the known format" in out
    assert "All good" not in out
    assert "matrix entry can be bumped" not in out


def test_clean_match_with_explicit_stale_verdict_and_missing_scope_cannot_claim_health(
        tmp_path, capsys):
    result = _result(compatibility={
        "verdict": "blocked_stale_sample",
        "blockers": ["sample_predates_cli"],
    })

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "compatibility assessment says the sample is stale" in out
    assert "All good" not in out
    assert "matrix entry can be bumped" not in out


def test_clean_match_with_malformed_compatibility_cannot_claim_health(tmp_path, capsys):
    result = _result(compatibility="monitoring_broken")

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "compatibility assessment is malformed" in out
    assert "All good" not in out


def test_clean_match_with_rich_current_assessment_still_says_all_good(tmp_path, capsys):
    result = _result(
        weekly={
            "local_schema": {
                "file": "/x/events.jsonl",
                "sampled_files": ["/x/events.jsonl"] * 5,
            },
            "discovery_path_contract": {"ok": True},
        },
        evidence={
            "schema_matches_baseline": True,
            "schema_diff": {
                "coverage_ratio": 0.8,
                "observed_event_count": 100,
                "unknown_only_is_empty": True,
            },
            "sample_freshness": {"is_stale": False},
        },
        compatibility={
            "verdict": "supports_installed_only",
            "scope": "installed",
            "blockers": [],
        },
    )

    code = steward_check._report("fx", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_OK == 0
    assert "All good: fx format matches the baseline" in out


def test_present_compatibility_assessment_overrides_thin_selected_diff(tmp_path, capsys):
    result = _result(
        evidence={
            "schema_matches_baseline": True,
            "schema_diff": {
                "coverage_ratio": 0.1,
                "observed_event_count": 2,
                "unknown_only_is_empty": True,
            },
            "sample_freshness": {"is_stale": False},
        },
        compatibility={
            "verdict": "supports_installed_only",
            "scope": "installed",
            "blockers": [],
        },
    )

    code = steward_check._report("codex", result, tmp_path)
    out = capsys.readouterr().out

    assert code == steward_check.EXIT_OK == 0
    assert "All good: codex format matches the baseline" in out


def test_drift_exits_one_and_writes_a_pasteable_issue(tmp_path, capsys):
    result = _result(evidence={
        "schema_matches_baseline": False,
        "schema_diff": {"unknown_types": ["brand_new_record"],
                        "unknown_keys": {"assistant": ["brand_new_key"]},
                        "missing_types": []},
    })
    code = steward_check._report("grok", result, tmp_path, write_sample=False)
    out = capsys.readouterr().out
    assert code == steward_check.EXIT_DRIFT == 1
    assert "A kind of record we have never seen before: brand_new_record" in out
    assert "New field(s) inside assistant: brand_new_key" in out
    issue = (tmp_path / "issue.md").read_text(encoding="utf-8")
    assert issue.startswith("Title: grok: session format drift")
    assert steward_check.STEWARD_DOC in issue


def test_missing_cli_exits_two_with_guidance(tmp_path, capsys):
    result = _result(installed={"argv": ["grok", "--version"], "parsed_version": None, "stderr": "no such file"})
    code = steward_check._report("grok", result, tmp_path)
    out = capsys.readouterr().out
    assert code == steward_check.EXIT_CANNOT_CHECK == 2
    assert "Could not find the grok CLI" in out
    assert "grok --version" in out


def test_no_sessions_exits_two_with_guidance(tmp_path, capsys):
    result = _result(weekly={"local_schema": {"error": "no_files_found", "roots": ["~/.grok/sessions"]}})
    code = steward_check._report("grok", result, tmp_path)
    out = capsys.readouterr().out
    assert code == 2
    assert "No grok sessions were found" in out
    assert "~/.grok/sessions" in out


def test_no_baseline_exits_two_rather_than_claiming_health(tmp_path, capsys):
    result = _result(evidence={"schema_matches_baseline": None, "schema_diff": None})
    code = steward_check._report("grok", result, tmp_path)
    out = capsys.readouterr().out
    assert code == 2
    assert "could not compare" in out


# --------------------------------------------------------------------------


def test_agent_list_comes_from_the_shared_matrix_map():
    # The map is imported from agent_watch, never re-declared. Two private
    # copies of it have drifted before, each time producing an empty baseline
    # and a report that the entire format had changed.
    agents = steward_check._known_agents()
    assert "grok" in agents
    assert set(agents) <= set(agent_watch.MATRIX_KEY_FOR_AGENT)


def test_public_agent_names_resolve_too():
    # STEWARDS.md calls them "Grok CLI" and "Claude Code", so those spellings --
    # which are the matrix keys -- have to work as well as the internal key.
    known = steward_check._known_agents()
    assert steward_check._resolve_agent("grok", known) == "grok"
    assert steward_check._resolve_agent("Grok-CLI", known) == "grok"
    assert steward_check._resolve_agent("claude_code", known) == "claude"
    assert steward_check._resolve_agent("not-an-agent", known) is None


@pytest.mark.parametrize("agent", steward_check._known_agents())
@pytest.mark.parametrize("sample_status", ["generated", "withheld", "unavailable", "disabled"])
def test_sample_outcomes_are_uniform_and_do_not_change_drift_verdict(
    tmp_path, monkeypatch, capsys, agent, sample_status,
):
    # Storage-specific extraction is outside this contract. Exercise the real
    # sample writer, privacy gate, report and exit code with each extractor result.
    def extract(*args, **kwargs):
        assert sample_status != "disabled", "--no-sample must not extract records"
        if sample_status == "unavailable":
            return []
        if sample_status == "withheld":
            return [{"type": "new_record", "model": "steward@example.com"}]
        return [{"type": "new_record", "text": "[trimmed for fixture]"}]

    monkeypatch.setattr(steward_check, "_collect_drifting_records", extract)
    result = _result(evidence={
        "schema_matches_baseline": False,
        "schema_diff": {"unknown_types": ["new_record"]},
    })
    code = steward_check._report(agent, result, tmp_path, write_sample=sample_status != "disabled")
    body = (tmp_path / "issue.md").read_text()
    output = capsys.readouterr().out
    assert code == steward_check.EXIT_DRIFT
    assert "A kind of record we have never seen before: new_record" in body
    assert f"Sample status: {sample_status}" in body
    assert f"Sample status: {sample_status}" in output
    assert "steward@example.com" not in body
    assert "hand-redact a few records yourself" not in body
    sample = tmp_path / "redacted-sample" / f"{agent}-drift-sample.jsonl"
    assert sample.exists() == (sample_status == "generated")
    if sample_status == "generated":
        assert "Attach the generated file" in body
        assert "sample is attached" not in body
    else:
        assert "Maintainers will assess whether more evidence is needed" in body
        assert "Do not paste raw sessions or hand-redact records" in body
        assert ("privacy check rejected" in body) == (sample_status == "withheld")


def test_plain_language_output_carries_no_emoji(tmp_path, capsys):
    steward_check._report("grok", _result(), tmp_path)
    out = capsys.readouterr().out
    assert all(ord(ch) < 0x2190 for ch in out), "steward output must stay plain ASCII-ish"
