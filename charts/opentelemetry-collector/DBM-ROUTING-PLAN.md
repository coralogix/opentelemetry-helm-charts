# Route database monitoring with resource attributes

This living ExecPlan follows `~/.codex/PLANS.md`. It describes a collector chart change that lets database activity and statements share the normal exporter and its sending queue while catalog events continue to reach the metadata endpoint. The emitted resource attribute identifies the kind of database event without changing headers on unrelated telemetry.

## Progress

- [x] (2026-12-15) Located chart source and created an isolated worktree from origin/main.
- [x] (2026-12-15) Implemented resource tagging, exporter reuse, examples, and release metadata.
- [x] (2026-12-15) Completed collector-version test run and final diff review.

## Surprises & Discoveries

The integration repository consumes this chart as a released dependency. The current chart generates special exporters and modifies headers on even shared metrics exporters. RDS logs only emit extracted plans. The existing examples explicitly supply the obsolete header.

## Decision Log

- Decision: Use shared pipeline resource processors for activity and statements, with the statements processor also on each RDS plans pipeline. Remove the attribute from catalog resources before catalog conversion. Keep the catalog exporter because its endpoint differs. Leave db-logs unassigned.
  Rationale: Resource attributes are per record resource; exporter headers are global to an exporter and cannot distinguish pipelines safely. Date: 2026-12-15.
- Decision: Do not point the integration chart at an unreleased dependency. Its update follows the collector chart release.
  Rationale: Its repository instructions require published versions and automated chart upgrades. Date: 2026-12-15.

## Outcomes & Retrospective

The chart now tags activity and statement resources, routes both through the configured log exporters, and isolates catalog metadata. All generated examples passed their consistency check. The collector runtime test verifies resource changes. The suite passed 52 tests with the chart collector version; five tests requiring a scratch PostgreSQL database were skipped.

## Context and Orientation

In `charts/opentelemetry-collector/templates/_db-monitoring.tpl`, per-target pipelines attach database identity, then forward logs to shared query, activity, plans, or catalog pipelines. RDS plans do not use a shared pipeline. The template clones the Coralogix exporter for query and catalog records, and adds a special header to exporters. `tests/test_db_monitoring.py` renders Helm configs and tests these paths. `examples/db-monitoring` and `examples/db-monitoring-receivers` demonstrate the feature.

## Plan of Work

Create resource processors that upsert `cx.source.integration.type` as `db-activity` or `db-statements`. Add them to the appropriate shared pipelines and the RDS plans pipeline; remove this attribute on the catalog path. Use the configured logs exporters directly for query, activity, plans and RDS plans, keeping the dedicated catalog exporter and metadata endpoint. Remove the global header mutation and obsolete example header. Update tests to verify actual processor placement, original exporters, preserved user headers and catalog isolation. Update documentation, bump chart version once, add a changelog entry and regenerate examples.

## Concrete Steps

From the repository root, edit the files above. Run `python3 -m unittest discover -s charts/opentelemetry-collector/tests`, `make generate-examples CHARTS=opentelemetry-collector`, and `make check-examples CHARTS=opentelemetry-collector`. Inspect `git diff --check` and `git status --short`. The optional collector-runtime tests require `OTELCOL_BINARY` pointing to a compatible collector binary.

## Validation and Acceptance

For two configured destinations, query, activity, plans and RDS plans must use the original exporters with their configured queues. Their resources must receive the correct integration type. Catalog must have no integration type and must keep its metadata ingress. Metrics must have no new integration type or header. User-supplied unrelated exporter headers must remain intact. Existing feature and batching tests must pass; runtime tests should be run if a suitable collector binary is available.

## Idempotence and Recovery

The worktree isolates these changes. Test and generation commands may be repeated. To discard only this work after saving desired changes, remove the worktree with Git; never remove another checkout or its untracked files. The integration chart should be upgraded only after release.

## Artifacts and Notes

The chart was rebased on version 0.145.0 and is bumped to 0.145.1. The integration remains on its released dependency until the new chart is published.

## Interfaces and Dependencies

Helm renders resource processors using `attributes` actions `upsert` and `delete`; the collector must include the resource processor. Python tests require Helm and PyYAML. Catalog export continues using `x-coralogix-ingress: metadata-as-otlp-logs/v1`.

Revision note (2026-12-15): Recorded the completed implementation and validation in progress.

Revision note (2026-12-15): Recorded passing collector-version validation and the skipped database-dependent tests.

Revision note (2026-12-15): Rebased on the collector 0.167.0 update and adjusted the pending chart version to 0.145.1.

Revision note (2026-12-15): Re-ran all 52 tests against collector 0.167.0 (five scratch PostgreSQL tests skipped) and checked regenerated examples after rebasing.
