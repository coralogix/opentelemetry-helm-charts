# [otel-collector] Add `profilesAnnotationFilter` preset

Closes #503 (supersedes; I've taken the PR over — see handoff note below).

## What

A new preset, `presets.profilesAnnotationFilter`, for the Coralogix OpenTelemetry collector chart. It filters **eBPF profiler** profiles on the profiles pipeline by a Pod annotation, with two modes:

- **`include`** (default): profile only Pods annotated `profiling.coralogix.com/enabled: "true"`, while SDK-generated profiles on the same pipeline pass through untouched.
- **`exclude`**: profile everything except Pods annotated `profiling.coralogix.com/enabled: "false"`.

```yaml
presets:
  profilesAnnotationFilter:
    enabled: true
    # mode: include            # include | exclude
    # annotations:             # override the default annotation(s)
    #   team.acme.com/profile: "on"
    # scopeName: go.opentelemetry.io/ebpf-profiler
```

How it works: the preset appends a `filter/profiles_annotations` processor (last) on the `profiles` pipeline, generates one OTTL condition per configured annotation (scoped to `instrumentation_scope.name == "go.opentelemetry.io/ebpf-profiler"`), and appends the matching `k8s.annotation.*` extraction entries to `k8sattributes/profiles` so the filter can see them.

## Verification

- Behavior render-verified for every mode/override/dependency path; `otelcol-contrib 0.165.0 validate` passes on the full profiles example with the filter enabled.
- Rendered-example diff is exactly `helm.sh/chart` label churn + config checksums (whitelist clean); 68/68 `validate-configs`; version-bump gate + changelog green.
- Three rounds of automated code review — every finding fixed and its thread resolved (nil-map crash guard, pipeline repositioning when users pre-wire the filter, `profilesCollection` enforcement, combined extract-annotation list surviving the config merge, verbatim preservation of user `key_regex` extraction entries, whole-condition YAML quoting for annotation values containing `: ` or ` #`).

## Release

- Chart re-versioned `0.143.10` → `0.143.11` (next patch on main), CHANGELOG entry added, all examples regenerated per the repo release hygiene.

## Handoff

The original PR (#503 by @NimrodAvni78) went stale (4.5 months, pre-rename wiring, examples never generated). After review, the work was completed on this branch with Nimrod's original commits preserved in history. This PR supersedes #503; #503 will be closed once this one is up.
