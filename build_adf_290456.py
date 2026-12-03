import json

def strong(text): return {"type": "strong", "content": [{"type": "text", "text": text}]}
def em(text): return {"type": "em", "content": [{"type": "text", "text": text}]}
def code(text): return {"type": "code", "content": [{"type": "text", "text": text}]}
def txt(text): return {"type": "text", "text": text}
def para(*nodes): return {"type": "paragraph", "content": list(nodes)}
def li(*nodes): return {"type": "listItem", "content": [para(*nodes)]}
def ul(*items): return {"type": "bulletList", "content": list(items)}
def h3(text): return {"type": "heading", "attrs": {"level": 3}, "content": [txt(text)]}
def link(text, url):
    return {"type": "text", "text": text, "marks": [{"type": "link", "attrs": {"href": url}}]}

P503 = "https://github.com/coralogix/opentelemetry-helm-charts/pull/503"

body = {"type": "doc", "version": 1, "content": [
    h3("High-stakes review fleet (2026-12-02) — 3 lenses, 4 real findings, all fixed & pushed"),
    para(txt("Dispatched a 3-lens read-only fleet on PR head "), code("2477cc87e"),
         txt(": adversarial helm-semantics / collector-semantics (OTTL + k8sattributes runtime behavior) / hygiene+docs. Verdicts: REQUEST-CHANGES (adversarial), APPROVE-WITH-NITS (collector), APPROVE-WITH-NITS (hygiene).")),
    para(txt("Findings fixed in commit "), code("7979057c8"), txt(" (now the PR head):")),
    ul(
        li(strong("[P2] nil-map render crash"), txt(" — user "),
           code("config.processors.k8sattributes/profiles: null"),
           txt(' (valid "delete this key" idiom, schema-legal) hit '), code("set"),
           txt(" on a nil map → obscure helm panic. Now fails with a clear "), code("[ERROR]"),
           txt(" message naming the override to remove.")),
        li(strong("[P2] filter stranded FIRST in the pipeline"), txt(" — if a user pre-wires "),
           code("filter/profiles_annotations"),
           txt(" in their pipeline list, the has-check skipped the append, leaving it BEFORE "),
           code("k8sattributes"),
           txt(" extraction → include mode silently dropped "), em("every"),
           txt(" eBPF profile. The preset now repositions it to the end. (Include-mode nil-comparison semantics verified from otelcol source: "),
           code('nil != "true"'), txt(" → true → dropped.)")),
        li(strong("[P2] "), code("profilesCollection"), strong(" requirement was documented, not enforced"),
           txt(" — enabling the filter with "), code("profilesCollection"),
           txt(" false (the default) silently no-oped; the define-level gate was unreachable because the wiring block gated on the same flag. Wiring now gates on the filter flag alone; the define fails loudly.")),
        li(strong("[P3 batch]"), txt(" extract-annotation dedupe by "), code("tag_name"),
           txt(" (user pre-extracting the same pod annotation got a duplicate entry); "),
           code("scopeName"), txt(" got "), code("minLength: 1"),
           txt(" (empty scope = filter that never matches); "), code("[ERROR]"),
           txt(" prefixes per repo AGENTS.md convention.")),
    ),
    para(txt("Collector-semantics lens (the load-bearing verification): the "), code("profiles.profile"),
         txt(" OTTL conditions are valid and semantically correct on contrib 0.165.0 — "),
         code("instrumentation_scope.name"),
         txt(" is a supported pprofile-context path ("), code("pkg/ottl/contexts/xprofile/ottlprofile/README.md"),
         txt("), missing-attribute comparisons resolve fail-safe with "), code("error_mode: ignore"),
         txt(", dotted "), code("tag_name"),
         txt(" extraction is officially documented and symmetric between extract and filter. Residual external risk (flagged, not blocking): the eBPF profiler agent's literal scope name is a separate release train from the collector — if it drifts, include mode silently stops filtering.")),
    para(txt("Also verified clean: rendered-example diff is exactly label+checksum churn across ~322 files (whitelist clean, re-verified after the fixes), schema/values parity, builder coverage (daemonset+deployment+CRD, no silent no-op paths), version gate + changelog heading count.")),
    para(txt("PR is on new head "), code("7979057c8"),
         txt(", CI re-running, mergeable. Docs nits (README section, exclude-mode example) noted for the author round.")),
]}
json.dump(body, open('/tmp/cx69962-adf-290456.json', 'w'))
print('ADF for 290456 written')
