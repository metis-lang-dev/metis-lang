#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# metis-lang standalone gates — no python, no framework: ocamlopt + a
# C++17 compiler. The committed goldens carry the referee expectations
# (M/Z trailing floats, produced by the metispy referee); everything
# symbolic is reproduced here byte-for-byte and the C++ interpreter
# must then reproduce every expectation by table ops alone.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CXX=${CXX:-g++}
WORK=${TMPDIR:-/tmp}/metis-lang-check.$$
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

echo "== 1. build metisc (stdlib-only ocamlopt)"
make -s -C "$ROOT/src" metisc

echo "== 2. metisc --selftest (FIPS 180-4 vectors)"
"$ROOT/src/metisc" --selftest | grep -q "selftest ok"

echo "== 3. roundtrip: parse (pretty a) = a over the corpus"
"$ROOT/src/metisc" --roundtrip "$ROOT/corpus/manifest.txt"

echo "== 4. symbolic parity: emitted corpus == goldens minus referee floats"
"$ROOT/src/metisc" "$ROOT/corpus/manifest.txt" \
    | grep -v '^#' > "$WORK/emitted.txt"
grep -v '^#' "$ROOT/corpus/goldens/ir_goldens.txt" \
    | awk '/^[MZ] /{NF--; print; next}{print}' OFS=' ' > "$WORK/gold_sym.txt"
diff -u "$WORK/gold_sym.txt" "$WORK/emitted.txt"

echo "== 5. canonical keys: every case keyed; include-splitting is identity-invariant"
"$ROOT/src/metisc" --keys "$ROOT/corpus/manifest.txt" > "$WORK/keys.txt"
n_cases=$(grep -c '^case ' "$ROOT/corpus/manifest.txt")
n_keys=$(grep -c '^K ' "$WORK/keys.txt")
[ "$n_cases" -eq "$n_keys" ] || { echo "keys: $n_keys/$n_cases"; exit 1; }
k_inc=$(awk '$1=="K" && $2=="cascade-inc"{print $3}' "$WORK/keys.txt")
k_one=$(awk '$1=="K" && $2=="cascade"{print $3}' "$WORK/keys.txt")
[ -n "$k_inc" ] && [ "$k_inc" = "$k_one" ] \
    || { echo "include-invariance broken"; exit 1; }

echo "== 6. the interpreter gate: metisc artifact + committed expectations -> C++"
# merge: symbolic lines from metisc, referee floats from the goldens.
grep -v '^#' "$ROOT/corpus/goldens/ir_goldens.txt" > "$WORK/gold_full.txt"
awk 'NR==FNR { gold[FNR]=$0; next }
     /^[MZ] / { n=split(gold[FNR], g, " "); print $0, g[n]; next }
     { print }' \
    "$WORK/gold_full.txt" "$WORK/emitted.txt" \
    > "$WORK/merged.txt"
"$CXX" -std=c++17 -O2 -I"$ROOT/runtime/include" \
    "$ROOT/runtime/tools/metis_run.cpp" -o "$WORK/metis_run"
"$WORK/metis_run" "$WORK/merged.txt" > "$WORK/run.out" || true
awk '/IR PARITY/ { split($3, s, "/");
                   if (s[1] == s[2] && s[2] > 0) found = 1 }
     END { exit !found }' "$WORK/run.out" \
    || { cat "$WORK/run.out"; exit 1; }
grep "IR PARITY" "$WORK/run.out"

echo "== 7. sampler wire: metisc --sample == goldens; C++ replays them"
"$ROOT/src/metisc" --sample "$ROOT/corpus/sample_manifest.txt" \
    > "$WORK/sample.txt"
grep -v '^#' "$ROOT/corpus/goldens/sample_goldens.txt" > "$WORK/sample_gold.txt"
grep -v '^#' "$WORK/sample.txt" > "$WORK/sample_mine.txt"
diff -u "$WORK/sample_gold.txt" "$WORK/sample_mine.txt"
"$CXX" -std=c++17 -O2 -I"$ROOT/runtime/include" \
    "$ROOT/runtime/tools/sample_run.cpp" -o "$WORK/sample_run"
"$WORK/sample_run" "$ROOT/corpus/goldens/sample_goldens.txt" \
    > "$WORK/sample.out" || true
awk '/SAMPLE PARITY/ { split($3, s, "/");
                       if (s[1] == s[2] && s[2] > 0) found = 1 }
     END { exit !found }' "$WORK/sample.out" \
    || { cat "$WORK/sample.out"; exit 1; }
grep "SAMPLE PARITY" "$WORK/sample.out"

echo "== 8. embedded directives: '#' lines are compiler-invisible; --run replays them (#interactive: EOF -> the sampler)"
# the corpus love triangle (corpus/ceptre/: the Ceptre port, under
# interactive-lp's license) carries the origin's trace as '#'-directives;
# it must still roundtrip (gate here, not 3: it is not a manifest case)
# and --run must reproduce the committed seeded traces byte-for-byte.
printf 'case love-triangle-rt\nllp love_triangle.llp\nsteps 1\nend\n' \
    > "$WORK/rt_directives.txt"
cp "$ROOT/corpus/ceptre/love_triangle.llp" "$WORK/"
"$ROOT/src/metisc" --roundtrip "$WORK/rt_directives.txt"
"$ROOT/src/metisc" --run "$ROOT/corpus/ceptre/love_triangle.llp" > "$WORK/run.txt"
diff -u "$ROOT/corpus/goldens/run_goldens.txt" "$WORK/run.txt"
# '#interactive go' with stdin closed (spec 07 P2; agent-no-intent
# s-7fd29000 B): one menu, then the sampler for every later choice —
# the same seeded wire as the plain run, and a hang fails in 20 s
mkdir -p "$WORK/ia"
cp "$ROOT/corpus/ceptre/love_triangle.llp" "$WORK/ia/"
echo "#interactive go" >> "$WORK/ia/love_triangle.llp"
timeout 20 "$ROOT/src/metisc" --run "$WORK/ia/love_triangle.llp" </dev/null \
    > "$WORK/ia/run.txt" 2> "$WORK/ia/err.txt" \
    || { echo "--run on an #interactive program, stdin closed: rc $?"; exit 1; }
diff -u "$ROOT/corpus/goldens/run_goldens.txt" "$WORK/ia/run.txt"
[ "$(grep -c 'choose an event' "$WORK/ia/err.txt")" = 1 ] \
    || { echo "a menu after EOF"; cat "$WORK/ia/err.txt"; exit 1; }

echo "== 9. Horn facts: vars quantified (spec 5); singleton vars warn (advisory)"
# fact_vars.llp: eq(X,X) must admit the rule (quantified reading), and
# plus(n0,N,M) must warn twice on stderr — byte-identical to metispy
# (tests/lang/test_fact_vars.py reads the same golden).
"$ROOT/src/metisc" --run "$ROOT/corpus/fact_vars.llp" </dev/null \
    > "$WORK/fv_run.txt" 2> "$WORK/fv_err.txt"
diff -u "$ROOT/corpus/goldens/fact_vars_run.txt" "$WORK/fv_run.txt"
grep '^warning' "$WORK/fv_err.txt" > "$WORK/fv_warn.txt" || true
diff -u "$ROOT/corpus/goldens/warn_goldens.txt" "$WORK/fv_warn.txt"

echo "== 10. constants: argument constants are members of the declared type"
# const_check_bad.llp is a NEGATIVE fixture: compilation must fail with
# exactly the committed findings (metispy test_fact_vars.py reads the
# same golden, modulo its 'line N: ' prefix on rule/link findings).
if "$ROOT/src/metisc" --run "$ROOT/corpus/const_check_bad.llp" \
    </dev/null > /dev/null 2> "$WORK/cc_err.txt"; then
  echo "const_check_bad.llp compiled — the membership check is missing"
  exit 1
fi
diff -u "$ROOT/corpus/goldens/const_check_goldens.txt" "$WORK/cc_err.txt"

echo "== 11. structured diagnostics (spec 08 D2): text + JSON goldens, registry"
# corpus/diag, one run per phase: diag_compile.llp (compile),
# diag_kernel.llp (kernel; its containment-produce SUBJECT lives in the
# included diag_dom.llp — pins include-path location splicing),
# diag_pack.llp against diag_pack_base.llp (admission), and the fatal
# compile rows diag_cycle_a.llp (include-cycle), diag_extends.llp
# (extends-no-base), and diag_abstract.llp (ground: a lifted file that
# compiles alone, its abstract type refused at grounding, spec 12). JSON
# is compared with loc.file -> basename.
diag_runs() {
  ( cd "$ROOT/corpus/diag"
    "$ROOT/src/metisc" "$1" diag_compile.llp
    "$ROOT/src/metisc" "$1" diag_kernel.llp
    "$ROOT/src/metisc" "$1" diag_pack.llp --base diag_pack_base.llp
    "$ROOT/src/metisc" "$1" diag_cycle_a.llp
    "$ROOT/src/metisc" "$1" diag_hiding_unknown.llp
    "$ROOT/src/metisc" "$1" diag_hiding_shadow.llp
    "$ROOT/src/metisc" "$1" diag_rule_duplicate.llp
    "$ROOT/src/metisc" "$1" diag_extends.llp
    "$ROOT/src/metisc" "$1" diag_abstract.llp
    "$ROOT/src/metisc" "$1" diag_closure.llp
    "$ROOT/src/metisc" "$1" diag_negation.llp
    "$ROOT/src/metisc" "$1" diag_tuples.llp
    "$ROOT/src/metisc" "$1" diag_types.llp
    "$ROOT/src/metisc" "$1" diag_types_pack.llp --base diag_types_base.llp
    "$ROOT/src/metisc" "$1" diag_interface.llp
    "$ROOT/src/metisc" "$1" diag_interface_one.llp )
}
diag_runs --diagnostics > "$WORK/diag.txt"
diff -u "$ROOT/corpus/goldens/diag_goldens.txt" "$WORK/diag.txt"
diag_runs --diagnostics-json \
  | sed -E 's#"file":"([^"]*/)?([^"/]*)"#"file":"\2"#' > "$WORK/diag.jsonl"
diff -u "$ROOT/corpus/goldens/diag_goldens.jsonl" "$WORK/diag.jsonl"
"$ROOT/src/metisc" --diag-registry > "$WORK/diag_registry.txt"
diff -u "$ROOT/corpus/goldens/diag_registry.txt" "$WORK/diag_registry.txt"
# a pack's BASE that fails to compile is an ERROR (exit != 0), never
# listed as the pack's diagnostics (metispy diagnose() raises alike)
if ( cd "$ROOT/corpus/diag" && "$ROOT/src/metisc" --diagnostics \
       diag_pack.llp --base diag_compile.llp ) > /dev/null 2>&1; then
  echo "--diagnostics with a failing base exited 0"; exit 1
fi
# a lifted file grounds only through an instance that completes it:
# --run refuses diag_abstract.llp's abstract type (spec 12 P3), exit 1,
# with the committed finding (metispy test_abstract_types reads it too)
if ( cd "$ROOT/corpus/diag" && "$ROOT/src/metisc" --run diag_abstract.llp ) \
     > /dev/null 2> "$WORK/abstract_run.txt"; then
  echo "--run grounded an abstract type"; exit 1
fi
diff -u "$ROOT/corpus/goldens/abstract_run_goldens.txt" "$WORK/abstract_run.txt"
# metisc FILE.llp compiles only (spec 12 step 2): the lifted file passes
# with its advisory; a failing compile lists each error as
# `file:line: text` and exits 1 — the metis shell's cannot-serve lines
# (metispy test_abstract_types reads the same golden)
( cd "$ROOT/corpus/diag"
  for f in diag_abstract.llp diag_compile.llp diag_kernel.llp; do
    "$ROOT/src/metisc" "$f" && echo "rc 0" || echo "rc $?"
  done ) > "$WORK/compile_file.txt" 2>&1
diff -u "$ROOT/corpus/goldens/compile_file_goldens.txt" "$WORK/compile_file.txt"
# every compile/kernel/admission/ground code has a D2 fixture row (loop
# and runtime codes get theirs with the REPL surface; internal codes are
# unreachable from source; retired codes have no emitter)
for code in $(awk '$3 == "compile" || $3 == "kernel" || $3 == "admission" \
                   || $3 == "ground" {print $1}' "$WORK/diag_registry.txt"); do
  grep -qE "^(error|warning|note) $code " "$WORK/diag.txt" \
    || { echo "code $code has no D2 fixture row"; exit 1; }
done

echo "== 12. product wires: metisc --wire == metispy's bundle wire, every catalog package"
# bundle-compiler step 1: corpus/catalog holds the catalog packages' served
# sources and corpus/goldens/catalog_wires the ground.wire metispy's emitter
# makes of them (metispy tools/gen_catalog_wires.py: commit + generator hash
# on line 1); metisc --wire (program + extensions, #init/#steps, the B port
# manifest, the w sections, repr doubles) must reproduce each byte for byte.
# wire_ports.llp is the synthetic case: every port kind, a complement, doubles
# whose shortest text is not trivial.
n_wires=0
while read -r name program exts; do
  case "$name" in ''|'#'*) continue ;; esac
  set -- --wire "$ROOT/$program"
  for e in $exts; do set -- "$@" --extension "$ROOT/$e"; done
  "$ROOT/src/metisc" "$@" > "$WORK/wire_$name.txt"
  tail -n +2 "$ROOT/corpus/goldens/catalog_wires/$name.wire" \
    | diff -u - "$WORK/wire_$name.txt"
  n_wires=$((n_wires + 1))
done < "$ROOT/corpus/catalog/manifest.txt"
n_gold=$(ls "$ROOT/corpus/goldens/catalog_wires" | wc -l)
[ "$n_wires" -gt 0 ] && [ "$n_wires" -eq "$n_gold" ] \
    || { echo "product wires: $n_wires checked, $n_gold goldens"; exit 1; }
echo "PRODUCT WIRES $n_wires/$n_gold"

echo "== 13. interface check (spec 15 §6): metisc --interface == goldens, every composition"
# corpus/iface/<case>/…/composition.yaml: the alfworld and minihack tree
# installs (metis-worlds main bccfa7b, nina's gen_hier / mh_hier, each
# with its family interface package iface/<family>.llp; alfworld's task
# with its world model eval/*.llp, spec 16 §3), kitchen_pot
# (metis-catalog master 8f2bc93) and one deliberately broken composition
# per check; the
# listing (stdout and stderr) and the exit code, from corpus/iface so
# every path in it is relative; the iface/ units are the toolchain's
# standard units (iface/ at the root, spec/17 amendment 5): no METIS_HOME
n_if=0
# (road_home is the link's case of a capacity under a relative METIS_HOME, section 15: not an interface case)
for comp in $(cd "$ROOT/corpus/iface" && find . -name composition.yaml -not -path './road_home/*' | sed 's#^\./##' | sort); do
  name=${comp%%/*}
  rc=0
  ( cd "$ROOT/corpus/iface" && \
      "$ROOT/src/metisc" --interface "$comp" ) \
      > "$WORK/iface_$name.txt" 2>&1 || rc=$?
  echo "rc $rc" >> "$WORK/iface_$name.txt"
  diff -u "$ROOT/corpus/goldens/iface/$name.txt" "$WORK/iface_$name.txt"
  n_if=$((n_if + 1))
done
n_gold=$(ls "$ROOT/corpus/goldens/iface" | wc -l)
[ "$n_if" -gt 0 ] && [ "$n_if" -eq "$n_gold" ] \
    || { echo "interface: $n_if compositions, $n_gold goldens"; exit 1; }
echo "INTERFACE $n_if/$n_gold"

echo "== 14. the one-tick instrument (spec 16 §6, §7): metisc --evaluate == --brute == goldens"
# corpus/evaluate/*.llp with #evaluate lines: wgc and bridge-torch
# (metis-catalog master 8f2bc93, copied) and kitchen_pot's cook_a
# (corpus/iface) with beliefs, the wick sweep 15/14/13, one fixture per
# refusal. Then every case YAML (…/cases/*.yaml, spec 16 §5, with its
# manifest): the same fixtures as cases, whose listing must be the
# embedded form's golden byte for byte, and the case-only ones (a lone
# belief, the cases/ manifest convention, port-function, port-unknown,
# a bad key, queries over a world model — wgc_world, and alfworld's
# installed task over its eval/world.llp — model-path, and the lane: a
# port read as a table by step, by event or by tick (the crossing),
# spec 16 §10.1). The listing
# (stdout and stderr) and the exit code == the
# golden; every exact V line (`= p/q`) == the brute-force referee's, as
# rationals; a cut line's interval holds the referee's value through the
# fixture's own #expect
n_ev=0
ev_check() {   # $1 the file, relative to corpus/evaluate; $2 its golden's name
  rc=0
  ( cd "$ROOT/corpus/evaluate" && \
      "$ROOT/src/metisc" --evaluate "$1" ) > "$WORK/ev_$2.txt" 2>&1 || rc=$?
  echo "rc $rc" >> "$WORK/ev_$2.txt"
  diff -u "$ROOT/corpus/goldens/evaluate/$2.txt" "$WORK/ev_$2.txt"
  if [ "$rc" -eq 0 ]; then
    ( cd "$ROOT/corpus/evaluate" && \
        "$ROOT/src/metisc" --evaluate "$1" --brute ) > "$WORK/br_$2.txt"
    grep '^V .* = ' "$WORK/ev_$2.txt" | sed 's/ worlds .*//' > "$WORK/ev_$2.v"
    sed 's/ worlds .*//' "$WORK/br_$2.txt" | grep -F -x -f "$WORK/ev_$2.v" \
      > "$WORK/br_$2.v" || true
    cmp -s "$WORK/ev_$2.v" "$WORK/br_$2.v" \
      || { echo "evaluate: $1: --evaluate and --brute differ"; \
           diff "$WORK/ev_$2.v" "$WORK/br_$2.v"; exit 1; }
  fi
  n_ev=$((n_ev + 1))
}
for f in $(cd "$ROOT/corpus/evaluate" && grep -l '^#evaluate' *.llp | sort); do
  ev_check "$f" "${f%.llp}"
done
n_case=0
for c in $(cd "$ROOT/corpus/evaluate" && find . -path '*/cases/*.yaml' | sed 's#^\./##' | sort); do
  ev_check "$c" "$(basename "$c" .yaml)"
  n_case=$((n_case + 1))
done
n_gold=$(ls "$ROOT/corpus/goldens/evaluate" | wc -l)
n_names=$( (cd "$ROOT/corpus/evaluate" && grep -l '^#evaluate' *.llp | sed 's/\.llp$//'; \
            find . -path '*/cases/*.yaml' -exec basename {} .yaml \;) | sort -u | wc -l)
[ "$n_ev" -gt 0 ] && [ "$n_names" -eq "$n_gold" ] \
    || { echo "evaluate: $n_names fixtures, $n_gold goldens"; exit 1; }
echo "EVALUATE $n_ev/$n_ev ($n_case case YAMLs, $n_gold goldens)"

echo "== 15. the link (spec 17 §4): metisc --link --check == goldens, the image hash; one image written, its tar round trip"
# corpus/iface: kitchen_pot (its capacity's type domain = the specialists, spec 17 L13), road (metis-worlds main
# e7bc8ba road/domains, the programs and manifests), the alfworld and minihack trees (their composition.yaml gains
# planner:, routing: and priority:, the facts their hand directors held), each with its HAND director (transitional,
# L17: the derived facts compared); kitchen_pot and alfworld again with a GENERATED director (composition_gen.yaml:
# a direct: with no package). The listing (stdout and stderr) and the exit code == the golden.
n_ln=0
for case in kitchen_pot:kitchen_pot/composition.yaml kitchen_pot_gen:kitchen_pot/composition_gen.yaml \
            road:road/composition.yaml alfworld:alfworld/domains/hier/composition.yaml \
            alfworld_gen:alfworld/domains/hier/composition_gen.yaml minihack:minihack/domains/hier/composition.yaml \
            road_home:road_home/composition.yaml:road_home_lib; do
  # name:composition[:METIS_HOME] — road_home's capacity is found under a RELATIVE METIS_HOME (the road Makefile's
  # default): L14 compares the normalized paths, the members' include closures and the capacity alike
  name=${case%%:*}; rest=${case#*:}; comp=${rest%%:*}; home=; [ "$rest" != "$comp" ] && home=${rest#*:}
  rc=0
  ( cd "$ROOT/corpus/iface" && \
      env ${home:+METIS_HOME="$home"} "$ROOT/src/metisc" --link "$comp" --check ) > "$WORK/link_$name.txt" 2>&1 || rc=$?
  echo "rc $rc" >> "$WORK/link_$name.txt"
  diff -u "$ROOT/corpus/goldens/link/$name.txt" "$WORK/link_$name.txt"
  n_ln=$((n_ln + 1))
done
n_gold=$(ls "$ROOT/corpus/goldens/link" | wc -l)
[ "$n_ln" -eq "$n_gold" ] || { echo "link: $n_ln cases, $n_gold goldens"; exit 1; }
# the director runs on the order the link records (spec/17 amendment 2): a chain of declared pairs reaches its generated facts
mkdir -p "$WORK/closure"
cp -r "$ROOT/corpus/iface/alfworld" "$WORK/closure/a"
printf 'priority: [[task, nav], [nav, access]]\n' >> "$WORK/closure/a/domains/hier/composition_gen.yaml"
( cd "$WORK/closure" && "$ROOT/src/metisc" --link a/domains/hier/composition_gen.yaml --check ) > "$WORK/closure/out.txt" 2>&1 || true
grep -q '^  priority(task, access)\.$' "$WORK/closure/out.txt" \
    || { echo "link: the director's priority is not the closure"; cat "$WORK/closure/out.txt"; exit 1; }
# written: the directory named by the golden's hash, its tar the same files
h=$(sed -n 's/^image kitchen_pot_gen v-\([0-9a-f]*\)$/\1/p' "$ROOT/corpus/goldens/link/kitchen_pot_gen.txt")
( cd "$ROOT/corpus/iface" && \
    "$ROOT/src/metisc" --link kitchen_pot/composition_gen.yaml -o "$WORK/img" --tar ) > /dev/null 2>&1
img="$WORK/img/kitchen_pot_gen.image.v-$h"
[ -f "$img/image.json" ] && [ -f "$img/image.lock" ] && [ -f "$img/members/tree_director/ground.wire" ] \
    || { echo "link: no image at $img"; exit 1; }
mkdir -p "$WORK/untar" && tar -xf "$img.tar" -C "$WORK/untar"
diff -r "$img" "$WORK/untar/kitchen_pot_gen.image.v-$h"
echo "LINK $n_ln/$n_gold (image v-$h written, tar identical)"

echo "== 16. metisc build (spec 17 §7): stale members compiled, the rest reused; the hash the link's; metisc check"
# a copy of corpus/iface/kitchen_pot: built twice (all compiled, then all reused, one hash), then one member's
# #init edited (compiler-invisible, yet in its wire): only that member recompiled, a new hash
cp -r "$ROOT/corpus/iface/kitchen_pot" "$WORK/bk"
bk() { ( cd "$WORK" && "$ROOT/src/metisc" build bk 2>/dev/null ) | grep -E '^(image|build)'; }
b1=$(bk); b2=$(bk)
echo "$b1" | grep -q 'build reused 0 \[\] compiled 3' || { echo "build 1: $b1"; exit 1; }
echo "$b2" | grep -q 'build reused 3 .* compiled 0 \[\]' || { echo "build 2: $b2"; exit 1; }
[ "$(echo "$b1" | head -1)" = "$(echo "$b2" | head -1)" ] || { echo "build: two hashes for one source"; exit 1; }
echo "#init idle 1" >> "$WORK/bk/cook_a/cook_a.llp"
b3=$(bk)
echo "$b3" | grep -q 'build reused 2 \[pot_director cook_b\] compiled 1 \[cook_a\]' || { echo "build 3: $b3"; exit 1; }
[ "$(echo "$b3" | head -1)" != "$(echo "$b1" | head -1)" ] || { echo "build: an edited member, the same hash"; exit 1; }
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" check kitchen_pot ) > "$WORK/chk.txt" 2>&1 \
    || { tail -3 "$WORK/chk.txt"; exit 1; }
grep -q '^image kitchen_pot v-' "$WORK/chk.txt" || { echo "check: no image line"; exit 1; }
echo "BUILD 3/3 (compiled 3, reused 3, recompiled 1 of 3) + check"

echo "== 17. deployment plans (spec 17 §5): metisc --link --plan == goldens; the image's hash unchanged by a plan"
# kitchen_pot with response: 3 (composition_split.yaml: a socket's budget 1 + the director's latency 2): split
# {cook_a} | {cook_b, pot_director} (the protocol's reports one way, grants and cancels the other), the operator's
# shape (every member in the runtime; the agent process hosts the world's order and stop, amendment 2), and one
# plan of refusals (plan-member, plan-world, plan-tick-layer, L18 with the budget)
n_pl=0
for p in split operator bad unhosted; do
  rc=0
  ( cd "$ROOT/corpus/iface" && \
      "$ROOT/src/metisc" --link kitchen_pot/composition_split.yaml --check --plan "kitchen_pot/plans/$p.yaml" ) \
      > "$WORK/plan_$p.txt" 2>&1 || rc=$?
  echo "rc $rc" >> "$WORK/plan_$p.txt"
  diff -u "$ROOT/corpus/goldens/plans/$p.txt" "$WORK/plan_$p.txt"
  n_pl=$((n_pl + 1))
done
n_gold=$(ls "$ROOT/corpus/goldens/plans" | wc -l)
[ "$n_pl" -eq "$n_gold" ] || { echo "plans: $n_pl plans, $n_gold goldens"; exit 1; }
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link kitchen_pot/composition_split.yaml \
    -o "$WORK/pimg" --plan kitchen_pot/plans/split.yaml --plan kitchen_pot/plans/operator.yaml ) > "$WORK/pimg.txt" 2>&1
h0=$(sed -n 's/^image kitchen_pot_split v-//p' "$ROOT/corpus/goldens/plans/split.txt")
h1=$(sed -n 's/^image kitchen_pot_split v-//p' "$WORK/pimg.txt")
[ "$h0" = "$h1" ] && [ -f "$WORK/pimg/kitchen_pot_split.image.v-$h1/plans/split.json" ] \
    && [ -f "$WORK/pimg/kitchen_pot_split.image.v-$h1/plans/operator.json" ] \
    || { echo "plans: the image v-$h1 (the golden's v-$h0) or its plans/ missing"; exit 1; }
echo "PLANS $n_pl/$n_gold (image v-$h1 with plans/split.json and plans/operator.json, its hash unchanged)"
# a world command's port (spec/17 amendment 6): corpus/iface/plan_ports has a command named for its rule (load) and one only in
# a rule's head (push, the rule named reply). L16 reads both; the plan's ports must too, or the head's command passes the
# link and never crosses
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link plan_ports/composition_ports.yaml --check --plan plan_ports/plans/bridge.yaml ) \
    > "$WORK/plan_ports.txt" 2>&1 || { echo "plan_ports: does not link"; cat "$WORK/plan_ports.txt"; exit 1; }
grep '^  transport ' "$WORK/plan_ports.txt" | diff -u "$ROOT/corpus/iface/plan_ports/ports.golden" -
grep -q 'plan-world-unnamed' "$WORK/plan_ports.txt" && { echo "plan_ports: a warning on a plan that names every command"; exit 1; }
# the same process with one command left out: it links, the port is gone, and the warning names it
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link plan_ports/composition_ports.yaml --check --plan plan_ports/plans/omit.yaml ) \
    > "$WORK/plan_omit.txt" 2>&1 || { echo "plan_ports: the omission does not link"; cat "$WORK/plan_omit.txt"; exit 1; }
grep -q '^warning plan plan-world-unnamed: omit: process bridge .* never cross: push$' "$WORK/plan_omit.txt" \
    || { echo "plan_ports: no warning for the command left out"; cat "$WORK/plan_omit.txt"; exit 1; }
! grep -q '^  transport push ' "$WORK/plan_omit.txt" || { echo "plan_ports: the command left out has a port"; exit 1; }
echo "PLAN PORTS 5/5 (a command by its rule's name, by its rule's head, a reading back; a command left out warned, no port)"

echo "== 18. the sidecars (spec 17 ruling 6): metisc's sidecar.json == metispy's, byte for byte, every corpus member"
# the four corpus images linked; each member's sidecar.json against corpus/goldens/sidecar/sidecars.sha256 (made by
# metispy's artifact.build, linker step 3); tools.json at the image root against the golden constant
n_sc=0
for c in kitchen_pot/composition.yaml road/composition.yaml alfworld/domains/hier/composition.yaml minihack/domains/hier/composition.yaml; do
  ( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link "$c" -o "$WORK/sc" ) > /dev/null 2>&1 \
      || { echo "sidecars: $c does not link"; exit 1; }
done
while read -r h b name; do
  img=${name%%/*}; m=${name#*/}
  f=$(ls -d "$WORK"/sc/"$img".image.v-*/members/"$m"/sidecar.json | head -1)
  got=$(sha256sum "$f" | cut -d' ' -f1)
  [ "$got" = "$h" ] || { echo "sidecar $name: $got, the golden $h"; exit 1; }
  n_sc=$((n_sc + 1))
done < "$ROOT/corpus/goldens/sidecar/sidecars.sha256"
cmp "$(ls -d "$WORK"/sc/kitchen_pot.image.v-*/tools.json | head -1)" "$ROOT/corpus/goldens/sidecar/tools.json"
echo "SIDECARS $n_sc/16 byte-equal + tools.json"

echo "== 19. the one-member image (spec 17 §2): metisc --link PKGDIR == golden; its sidecar the composition's"
# corpus/iface/kitchen_pot/cook_a linked alone (a package that runs alone is the one-member composition of itself):
# the listing == the golden, and its sidecar.json == the corpus golden's for kitchen_pot/cook_a (the same program)
rc=0
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link kitchen_pot/cook_a -o "$WORK/pk" ) \
    > "$WORK/pk.txt" 2>&1 || rc=$?
echo "rc $rc" >> "$WORK/pk.txt"
grep -v '^wrote ' "$WORK/pk.txt" | diff -u "$ROOT/corpus/goldens/package/cook_a.txt" -
want=$(awk '$3 == "kitchen_pot/cook_a" {print $1}' "$ROOT/corpus/goldens/sidecar/sidecars.sha256")
got=$(sha256sum "$(ls -d "$WORK"/pk/cook_a.image.v-*/members/cook_a/sidecar.json | head -1)" | cut -d' ' -f1)
[ "$got" = "$want" ] || { echo "package cook_a: sidecar $got, the golden $want"; exit 1; }
echo "PACKAGE 1/1 (cook_a alone: one member, its sidecar byte-equal)"

echo "== 20. the standard units (spec/17 amendment 5): root, std, METIS_HOME; L20 a name resolving nowhere"
# iface/ at the root is the toolchain's standard units: every gate above runs with no METIS_HOME. Here: a metisc
# copied away from the checkout finds them compiled in (the same image); the lock records each include's place and
# key, and places.std; an include name resolving nowhere is L20 (and --diagnostics-json's failure, exit 1)
unset METIS_HOME
mkdir -p "$WORK/std/bin" && cp "$ROOT/src/metisc" "$WORK/std/bin/metisc"
want=$(grep '^image ' "$ROOT/corpus/goldens/link/kitchen_pot_gen.txt")
got=$(cd "$ROOT/corpus/iface" && "$WORK/std/bin/metisc" --link kitchen_pot/composition_gen.yaml --check | grep '^image ')
[ "$got" = "$want" ] || { echo "std: a copied metisc links '$got', the golden '$want'"; exit 1; }
lock=$(ls -d "$WORK"/img/kitchen_pot_gen.image.v-*/image.lock | head -1)
grep -q "\"std\": \"$ROOT/iface\"" "$lock" || { echo "std: the lock has no places.std $ROOT/iface"; exit 1; }
n_std=$(grep -c '"place": "std"' "$lock")
n_key=$(grep -c '"key": "[0-9a-f]\{64\}"' "$lock")
[ "$n_std" -gt 0 ] && [ "$n_key" -gt "$n_std" ] || { echo "std: the lock's includes: $n_std std, $n_key keyed"; exit 1; }
cp -r "$ROOT/corpus/iface/kitchen_pot" "$WORK/std/kp"
printf 'include "iface/nowhere.llp".\n' >> "$WORK/std/kp/cook_b/cook_b.llp"
rc=0
( cd "$WORK/std" && "$ROOT/src/metisc" --link kp/composition_gen.yaml --check ) > "$WORK/std/l20.txt" 2>&1 || rc=$?
[ "$rc" -ne 0 ] && grep -q "^error L20 link-places: cook_b: include 'iface/nowhere.llp': not under " "$WORK/std/l20.txt" \
    || { echo "std: an include resolving nowhere is not L20 (rc $rc)"; cat "$WORK/std/l20.txt"; exit 1; }
rc=0
"$ROOT/src/metisc" --diagnostics-json "$WORK/std/kp/cook_b/cook_b.llp" > "$WORK/std/d.txt" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && grep -q "nowhere.llp" "$WORK/std/d.txt" \
    || { echo "std: --diagnostics-json on a nowhere include: rc $rc"; cat "$WORK/std/d.txt"; exit 1; }
echo "STD UNITS 4/4 (a copied metisc: compiled in; the lock's places and keys; L20; the diagnostics' failure)"

echo "== 21. generated level declarations (spec/16 amendment 1): metisc --levels == goldens; the level package builds"
# corpus/levels: one program (the alfworld_view level of policy-tuning-2 2f, standalone) and a manifest per case:
# alf_view generates type level, the belief's weight port (its variables the rule's) and the level pred, and agrees
# with a hand-declared evaluate level (fetch_risk over type risk); the others are the refusals (names that differ,
# an evaluate level undeclared, a hand pred that disagrees, a belief level over no belief), each naming the
# manifest line. metispy's metis.lang.levels is held to the same goldens (tests/test_levels_parity.py). Then the
# package's wire with its manifest == the golden, and it links as a one-member image (the program alone does not
# compile: its level declarations are the manifest's)
n_lv=0
for d in $(cd "$ROOT/corpus/levels" && ls -d */ | tr -d / | sort); do
  rc=0
  ( cd "$ROOT/corpus/levels" && "$ROOT/src/metisc" --levels "$d/domain.yaml" ) > "$WORK/lv_$d.txt" 2>&1 || rc=$?
  echo "rc $rc" >> "$WORK/lv_$d.txt"
  diff -u "$ROOT/corpus/goldens/levels/$d.txt" "$WORK/lv_$d.txt"
  n_lv=$((n_lv + 1))
done
n_gold=$(ls "$ROOT/corpus/goldens/levels"/*.txt | wc -l)
[ "$n_lv" -eq "$n_gold" ] || { echo "levels: $n_lv cases, $n_gold goldens"; exit 1; }
( cd "$ROOT/corpus/levels" && "$ROOT/src/metisc" --wire alf.llp --manifest alf_view/domain.yaml ) \
    | diff -u "$ROOT/corpus/goldens/levels/alf_view.wire" -
! ( cd "$ROOT/corpus/levels" && "$ROOT/src/metisc" --wire alf.llp ) > /dev/null 2>&1 \
    || { echo "levels: alf.llp compiled without its manifest"; exit 1; }
( cd "$ROOT/corpus/levels" && "$ROOT/src/metisc" --link alf_view -o "$WORK/lvimg" ) | grep -q '^result 0 error' \
    || { echo "levels: alf_view does not link"; exit 1; }
# the diagnostics with the manifest list nothing for the level package; without it, the generated pred is undeclared
[ -z "$(cd "$ROOT/corpus/levels" && "$ROOT/src/metisc" --diagnostics-json alf.llp --manifest alf_view/domain.yaml)" ] \
    || { echo "levels: --diagnostics-json --manifest lists something"; exit 1; }
( cd "$ROOT/corpus/levels" && "$ROOT/src/metisc" --diagnostics-json alf.llp ) | grep -q '"code":"pred-undeclared"' \
    || { echo "levels: --diagnostics-json without the manifest found no undeclared level pred"; exit 1; }
echo "LEVELS $n_lv/$n_gold (+ the package's wire, its link, its diagnostics with and without the manifest)"

echo "== 22. the director's stop (the standard unit, toolchain-units s-ddaed776): no grant mid-stop, over 10 seeds"
# corpus/stop: a stop while d2 holds r and d1's ticket waits (stop_waiter), and with nobody waiting (stop_nowaiter).
# iface/director_tree_domain.llp's stop_release frees r only when no ticket is left (serving at issue): every seed
# has exactly one stop_release (one revoke); with the waiter, one stop_dequeue and no grant_on_want (before the
# guard, a sampler's draw granted the waiter mid-stop and revoked it again: seeds 3, 6 and 10 here)
n_st=0
for sc in waiter nowaiter; do
  ( cd "$ROOT/corpus/stop" && "$ROOT/src/metisc" --run "stop_$sc.llp" ) > "$WORK/stop_$sc.txt" 2>&1 \
      || { echo "stop_$sc: metisc --run failed"; cat "$WORK/stop_$sc.txt"; exit 1; }
  bad=$(grep '^T ' "$WORK/stop_$sc.txt" | awk -v sc=$sc '{g = 0; r = 0; d = 0
          for (i = 3; i <= NF; i++) { if ($i ~ /^grant_on_want/) g++; if ($i ~ /^stop_release/) r++; if ($i ~ /^stop_dequeue/) d++ }
          if (r != 1 || g != 0 || (sc == "waiter" && d != 1) || (sc == "nowaiter" && d != 0)) print $2 }')
  [ "$(grep -c '^T ' "$WORK/stop_$sc.txt")" = 10 ] && [ -z "$bad" ] \
      || { echo "stop_$sc: seeds with a grant mid-stop or not one release: ${bad:-the run has no 10 seeds}"; exit 1; }
  n_st=$((n_st + 10))
done
# the committed action (spec/15 amendment 9): the counts per seed, by scene: a stop leaves a committed holder alone and
# passes the waiter over; a yield after it revokes and serves the next; a yield with no stop keeps r; preemption beats
# it; a commit and a stop in one beat are one or the other, never both
for sc in committed yield yield_nostop preempt race; do
  ( cd "$ROOT/corpus/stop" && "$ROOT/src/metisc" --run "stop_$sc.llp" ) > "$WORK/stop_$sc.txt" 2>&1 \
      || { echo "stop_$sc: metisc --run failed"; cat "$WORK/stop_$sc.txt"; exit 1; }
  bad=$(grep '^T ' "$WORK/stop_$sc.txt" | awk -v sc=$sc 'function n(r,   i, c) { c = 0
          for (i = 3; i <= NF; i++) if (index($i, r "[") == 1) c++
          return c }
        { ok = 0
          if (sc == "committed") ok = n("stop_committed") == 1 && n("stop_dequeue") == 1 && n("stop_release") == 0 && n("grant_on_want") == 0
          if (sc == "yield") ok = n("yield_owing") == 1 && n("owed_release") == 1 && n("grant_on_want") == 1 && n("stop_release") == 0
          if (sc == "yield_nostop") ok = n("commit_off") == 1 && n("owed_release") == 0 && n("yield_owing") == 0
          if (sc == "preempt") ok = n("preempt") == 1
          if (sc == "race") ok = (n("stop_release") == 1 && n("stop_committed") == 0) || (n("stop_release") == 0 && n("commit_on") == 1 && n("stop_committed") == 1)
          if (!ok) print $2 }')
  [ "$(grep -c '^T ' "$WORK/stop_$sc.txt")" = 10 ] && [ -z "$bad" ] \
      || { echo "stop_$sc: seeds off its counts: ${bad:-the run has no 10 seeds}"; sed -n 1,4p "$WORK/stop_$sc.txt"; exit 1; }
  n_st=$((n_st + 10))
done
echo "STOP $n_st/70 seeds (one revoke, the waiter passed over, no grant mid-stop; the committed action's five scenes)"

echo "== 22b. the stale release (spec/15 amendment 10, release-race s-c88bf623): each scene's one rule, over 10 seeds"
# corpus/release: a release of a grant that is over is consumed and changes nothing (the holder keeps R, whoever holds it),
# one of the grant held frees R, one from a member waiting with a ticket withdraws the ticket, one crossing a grant the member asked for ends that grant, not one by the routing, a waiting release or sleep ends when its holder has changed, a woken holder's ticket is passed over
n_rl=0
for sc in same_member:release_old on_free:release_on_free real:release_on_report late_gone:late_release_other \
          withdraw:unwant want:unwant crossed:release_crossed ticket:ticket_held late_other:late_other late_free:late_free late_real:release_late; do
  name=${sc%%:*}; rule=${sc#*:}
  ( cd "$ROOT/corpus/release" && "$ROOT/src/metisc" --run "release_$name.llp" ) > "$WORK/rel_$name.txt" 2>&1 \
      || { echo "release_$name: metisc --run failed"; cat "$WORK/rel_$name.txt"; exit 1; }
  ok=$(grep '^T ' "$WORK/rel_$name.txt" | grep -c " $rule\[")
  [ "$(grep -c '^T ' "$WORK/rel_$name.txt")" = 10 ] && [ "$ok" = 10 ] \
      || { echo "release_$name: $rule fired on $ok of 10 seeds"; sed -n 1,4p "$WORK/rel_$name.txt"; exit 1; }
  n_rl=$((n_rl + 10))
done
# young: the report waits or is taken after the tick's age, the sampler's order; either way R is freed once, on every seed
( cd "$ROOT/corpus/release" && "$ROOT/src/metisc" --run release_young.llp ) > "$WORK/rel_young.txt" 2>&1
[ "$(grep '^T ' "$WORK/rel_young.txt" | grep -cE ' (release_on_report|release_report_late)\[')" = 10 ] \
    || { echo "release_young: not freed once on every seed"; exit 1; }
# want: the release withdraws the old ticket, the request in its report keeps its new one, on every seed
[ "$(grep -c '^F .*queued(d1,r,t1):1' "$WORK/rel_want.txt")" = 10 ] || { echo "release_want: the new ticket did not stand"; exit 1; }
# old: another member holds; either rule takes it, the sampler's order; consumed on every seed, the holder keeps R
( cd "$ROOT/corpus/release" && "$ROOT/src/metisc" --run release_old.llp ) > "$WORK/rel_old.txt" 2>&1
[ "$(grep '^T ' "$WORK/rel_old.txt" | grep -cE ' (release_old|release_other)\[')" = 10 ] \
    || { echo "release_old: not consumed on every seed"; exit 1; }
echo "RELEASE $((n_rl + 20))/130 seeds (a stale release consumed, the new grant standing; a real one frees)"

echo "== 23. the grounding budget (metispy's METIS_GROUND_BUDGET, the sw-s2 OOM): unset as before; set, refused with the rule's words"
# corpus/budget: take reads a pair of terms nothing else binds, 2 x 40 x 40 = 3200 events. Unset, and at 3200, it
# grounds; at 3199 and 1000 it is refused, exit 1, while it enumerates; the refusal at 1000 == budget.refused, the
# text metispy's GroundBudget gives the same file (tests/test_ground_budget.py)
n_gb=0
for b in "" 3200; do
  ( cd "$ROOT/corpus/budget" && METIS_GROUND_BUDGET=$b "$ROOT/src/metisc" --run budget.llp ) > "$WORK/budget.txt" 2>&1 \
      && grep -q '^F 1 (done)' "$WORK/budget.txt" \
      || { echo "budget '${b:-unset}': did not ground"; cat "$WORK/budget.txt"; exit 1; }
  n_gb=$((n_gb + 1))
done
for b in 3199 1000; do
  if ( cd "$ROOT/corpus/budget" && METIS_GROUND_BUDGET=$b "$ROOT/src/metisc" --run budget.llp ) > "$WORK/budget.txt" 2>&1; then
    echo "budget $b: grounded past it"; exit 1
  fi
  grep -q "^error: ground-budget: take grounds more than $b events" "$WORK/budget.txt" \
      || { echo "budget $b: not refused with the rule's words"; cat "$WORK/budget.txt"; exit 1; }
  n_gb=$((n_gb + 1))
done
grep '^error' "$WORK/budget.txt" | diff "$ROOT/corpus/budget/budget.refused" - \
    || { echo "budget: the refusal differs from budget.refused"; exit 1; }
echo "BUDGET $n_gb/4 (unset and 3200 ground, 3199 and 1000 refused; the refusal == metispy's)"

echo "== 24. hiding at inclusion (spec/18 §3, hiding-include s-bd3b639d): the scenes, the key, the prints, the lock, the refusals"
# corpus/hiding: a unit, an includer hiding two rules (its fired rows == the golden, == the hand copy's), a name hidden twice
# silent, a rule hidden through a nested include, a stage left empty and legal; the key == the hand copy's, the --keys print
# carries the set. Refused: a name that is no rule, a qui link, one alternative head, what a nested include already hid
# (hiding-unknown); the includer's, a sibling's or a nested include's rule named again (hiding-shadow: the override spec/18
# rejects). corpus/iface/hiding: a hidden rule is neither reader nor producer in the interface check (L16 on a world command
# whose only sender is hidden); --interface and the lock carry the set, and a lock with no hiding has no field.
n_hi=0
for sc in use empty nested; do
  ( cd "$ROOT/corpus/hiding" && "$ROOT/src/metisc" --run "hiding_$sc.llp" ) > "$WORK/hi_$sc.txt" 2>&1 \
      || { echo "hiding_$sc: metisc --run failed"; cat "$WORK/hi_$sc.txt"; exit 1; }
  diff -u "$ROOT/corpus/goldens/hiding/hiding_$sc.txt" "$WORK/hi_$sc.txt"
  n_hi=$((n_hi + 1))
done
( cd "$ROOT/corpus/hiding" && "$ROOT/src/metisc" --run hiding_copy.llp ) | sed 's/hiding_copy/hiding_use/' | diff -u "$WORK/hi_use.txt" -
"$ROOT/src/metisc" --roundtrip "$ROOT/corpus/hiding/manifest.txt" > /dev/null
( cd "$ROOT/corpus/hiding" && "$ROOT/src/metisc" --keys manifest.txt ) > "$WORK/hi_keys.txt"
diff -u "$ROOT/corpus/goldens/hiding/keys.txt" "$WORK/hi_keys.txt"
[ "$(awk '$2=="hiding_use"{print $3}' "$WORK/hi_keys.txt" | head -1)" = "$(awk '$2=="hiding_copy"{print $3}' "$WORK/hi_keys.txt" | head -1)" ] \
    || { echo "hiding: the key is not the hand copy's"; exit 1; }
grep -q '^I hiding_use dir hiding_unit.llp [0-9a-f]* hiding (drop turn)$' "$WORK/hi_keys.txt" \
    || { echo "hiding: --keys does not print the set, sorted and once"; exit 1; }
for sc in bad_link:hiding-unknown:on bad_head:hiding-unknown:turn-1 bad_inner:hiding-unknown:drop \
          bad_own:hiding-shadow:drop bad_sibling:hiding-shadow:finish bad_nested:hiding-shadow:drop; do
  name=${sc%%:*}; rest=${sc#*:}; code=${rest%%:*}; rule=${rest#*:}
  ( cd "$ROOT/corpus/hiding" && "$ROOT/src/metisc" --diagnostics "hiding_$name.llp" ) > "$WORK/hi_$name.txt" 2>&1 || true
  grep -q "^error $code " "$WORK/hi_$name.txt" && grep -q "$rule" "$WORK/hi_$name.txt" \
      || { echo "hiding_$name: not $code on $rule"; cat "$WORK/hi_$name.txt"; exit 1; }
  rc=0; ( cd "$ROOT/corpus/hiding" && "$ROOT/src/metisc" --run "hiding_$name.llp" ) > /dev/null 2>&1 < /dev/null || rc=$?
  [ "$rc" -ne 0 ] || { echo "hiding_$name: --run does not refuse it"; exit 1; }
  n_hi=$((n_hi + 1))
done
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link hiding/composition_k.yaml --check ) > "$WORK/hi_k.txt" 2>&1 \
    || { echo "hiding: the unit does not link kept whole"; cat "$WORK/hi_k.txt"; exit 1; }
rc=0; ( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link hiding/composition_a.yaml --check ) > "$WORK/hi_a.txt" 2>&1 || rc=$?
[ "$rc" -ne 0 ] && grep -q '^error L16 link-world-in: push is produced by no member' "$WORK/hi_a.txt" \
    || { echo "hiding: a hidden rule still produces in the interface check"; cat "$WORK/hi_a.txt"; exit 1; }
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --interface hiding/composition_h.yaml ) > "$WORK/hi_h.txt" 2>&1 || true   # its exit says warnings
grep -q '^include dir \.\./base\.llp .* key [0-9a-f]* hiding (look) by h$' "$WORK/hi_h.txt" \
    || { echo "hiding: --interface does not print the set"; grep '^include' "$WORK/hi_h.txt"; exit 1; }
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link hiding/composition_h.yaml -o "$WORK/hi_img" ) > /dev/null 2>&1
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link hiding/composition_k.yaml -o "$WORK/hi_img" ) > /dev/null 2>&1
grep -q '"hiding": \["look"\]' "$WORK"/hi_img/hiding_h.image.v-*/image.lock \
    || { echo "hiding: the lock does not record the set"; exit 1; }
! grep -q '"hiding"' "$WORK"/hi_img/hiding_k.image.v-*/image.lock || { echo "hiding: a lock with no hiding has the field"; exit 1; }
# a hidden rule is no reader: look alone reads tick__stop, so h's in goes unread and k's does not
grep -q '^warning I2 h: in tick__stop is read by no rule (in-unread)$' "$WORK/hi_h.txt" \
    || { echo "hiding: a hidden rule still reads in the interface check"; exit 1; }
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link hiding/composition_h.yaml --check ) > "$WORK/hi_hl.txt" 2>&1
[ "$(sed -n 's/^result 0 error(s), \([0-9]*\) warning.*/\1/p' "$WORK/hi_hl.txt")" -eq \
  "$(( $(sed -n 's/^result 0 error(s), \([0-9]*\) warning.*/\1/p' "$WORK/hi_k.txt") + 1 ))" ] \
    || { echo "hiding: the kept unit should have one unread in fewer"; exit 1; }
# the sidecar walks the splice
grep -q '"rule": *"send"' "$WORK"/hi_img/hiding_h.image.v-*/members/h/sidecar.json \
    && ! grep -q '"rule": *"look"' "$WORK"/hi_img/hiding_h.image.v-*/members/h/sidecar.json \
    && grep -q '"rule": *"look"' "$WORK"/hi_img/hiding_k.image.v-*/members/k/sidecar.json \
    || { echo "hiding: the sidecar does not walk the splice"; exit 1; }
echo "HIDING $n_hi/9 (the scenes == goldens and the hand copy's rows and key; the refusals; the interface, the prints, the lock)"

echo "== 25. --interface and check on a generated director (iface-gendir s-428aed81): the director staged as the link stages it, a listing with no temporary's name; a missing package an error, not an uncaught exception"
n_gd=0
for c in gendir/composition.yaml kitchen_pot/composition_gen.yaml hiding/composition_h.yaml; do
  ( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --interface "$c" ) > "$WORK/gd_1.txt" 2>&1 \
    || { echo "gendir: --interface $c failed"; cat "$WORK/gd_1.txt"; exit 1; }
  ( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --interface "$c" ) > "$WORK/gd_2.txt" 2>&1
  cmp -s "$WORK/gd_1.txt" "$WORK/gd_2.txt" || { echo "gendir: --interface $c differs between two runs"; exit 1; }
  grep -q '^member tree_director direct generated/tree_director/tree_director\.llp key ' "$WORK/gd_1.txt" \
    || { echo "gendir: --interface $c does not list the generated director"; cat "$WORK/gd_1.txt"; exit 1; }
  ! grep -q 'metisc-link-' "$WORK/gd_1.txt" || { echo "gendir: --interface $c names the stage"; exit 1; }
  n_gd=$((n_gd+1))
done
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" check gendir ) > "$WORK/gd_c.txt" 2>&1 \
    && grep -q '^image gendir v-' "$WORK/gd_c.txt" \
    || { echo "gendir: metisc check failed"; cat "$WORK/gd_c.txt"; exit 1; }
n_gd=$((n_gd+1))
for f in --interface --link; do
  rc=0; ( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" "$f" gendir/composition_missing.yaml ) > "$WORK/gd_m.txt" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && grep -q '^error: .*nobody/domain\.yaml' "$WORK/gd_m.txt" \
    || { echo "gendir: $f on a missing package (rc $rc)"; cat "$WORK/gd_m.txt"; exit 1; }
  n_gd=$((n_gd+1))
done
echo "GENDIR $n_gd/6 (three generated directors listed the same twice; check; a missing package refused by both commands)"

echo "== 26. a rule named twice in a stage (dup-rule-names s-dfb61f45, spec/18 §4): across blocks and includes one error, with one set of words; a pack naming its base's rule refused at admission; two names legal"
n_dup=0
for s in blocks:aa include:aa nested:aa sibling:aa head:turn-1; do
  name=${s%%:*}; rule=${s##*:}
  ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --diagnostics "dup_$name.llp" ) > "$WORK/dup_$name.txt" 2>&1 || true
  [ "$(grep -c '^error ' "$WORK/dup_$name.txt")" -eq 1 ] && grep -q "^error rule-duplicate @ .* (act/$rule)$" "$WORK/dup_$name.txt" \
    || { echo "dup_$name: not one rule-duplicate on $rule"; cat "$WORK/dup_$name.txt"; exit 1; }
  rc=0; ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --run "dup_$name.llp" ) > "$WORK/dup_$name.run" 2>&1 < /dev/null || rc=$?
  [ "$rc" -ne 0 ] && grep -q "^error: rule $rule is named twice in stage act: a rule is final, and a second one is not added$" "$WORK/dup_$name.run" \
    || { echo "dup_$name: --run did not refuse in the words (rc $rc)"; cat "$WORK/dup_$name.run"; exit 1; }
  n_dup=$((n_dup+1))
done
for s in mixed:qui/back mixed_rule:act/back mixed_include:act/back mixed_head:act/back-1; do
  name=${s%%:*}; decl=${s##*:}
  ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --diagnostics "dup_$name.llp" ) > "$WORK/dup_$name.txt" 2>&1 || true
  [ "$(grep -c '^error ' "$WORK/dup_$name.txt")" -eq 1 ] && grep -q "^error rule-duplicate @ .* ($decl)\$" "$WORK/dup_$name.txt" \
    || { echo "dup_$name: a rule and a link share a name: not one rule-duplicate at $decl"; cat "$WORK/dup_$name.txt"; exit 1; }
  n_dup=$((n_dup+1))
done
for s in stages:act,settle stages_include:act,settle stages_head:act,settle; do
  name=${s%%:*}; st=${s##*:}; first=${st%%,*}; second=${st##*,}
  rc=0; ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --run "dup_$name.llp" ) > "$WORK/dup_$name.txt" 2>&1 < /dev/null || rc=$?
  [ "$rc" -ne 0 ] && grep -q "^error: rule [a-z-]*[0-9]* is named twice in stages $first and $second: a rule is final" "$WORK/dup_$name.txt" \
    || { echo "dup_$name: a name in two stages should be refused (rc $rc)"; cat "$WORK/dup_$name.txt"; exit 1; }
  n_dup=$((n_dup+1))
done
for name in link link_include link_nested; do
  ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --diagnostics "dup_$name.llp" ) > "$WORK/dup_$name.txt" 2>&1 || true
  [ "$(grep -c '^error ' "$WORK/dup_$name.txt")" -eq 1 ] && grep -q '^error rule-duplicate @ .* (qui/back)$' "$WORK/dup_$name.txt" \
    || { echo "dup_$name: not one rule-duplicate on the link"; cat "$WORK/dup_$name.txt"; exit 1; }
  n_dup=$((n_dup+1))
done
for s in pack:dup_unit:act/aa link_pack:dup_link_unit:qui/back mixed_pack:dup_link_unit:act/back mixed_pack_link:dup_link_unit:qui/aa stages_pack:dup_link_unit:done/aa; do
  name=${s%%:*}; rest=${s#*:}; base=${rest%%:*}; decl=${rest##*:}
  ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --diagnostics "dup_$name.llp" --base "$base.llp" ) > "$WORK/dup_$name.txt" 2>&1 || true
  [ "$(grep -c '^error ' "$WORK/dup_$name.txt")" -eq 1 ] && grep -q "^error pack-redeclares @ .* ($decl)\$" "$WORK/dup_$name.txt" \
    || { echo "dup_$name: not one pack-redeclares"; cat "$WORK/dup_$name.txt"; exit 1; }
  n_dup=$((n_dup+1))
done
( cd "$ROOT/corpus/iface" && "$ROOT/src/metisc" --link gendir/composition_dup.yaml --check ) > "$WORK/dup_link.txt" 2>&1 || true
grep -q '^error compile dup: does not compile: rule-duplicate: rule aa is named twice in stage act: a rule is final' "$WORK/dup_link.txt" \
    || { echo "dup: the link path does not carry the words"; cat "$WORK/dup_link.txt"; exit 1; }
n_dup=$((n_dup+1))
( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --run dup_ok.llp ) > "$WORK/dup_ok.txt" 2>&1 < /dev/null \
    && grep -q '^T 1 aa bb$' "$WORK/dup_ok.txt" \
    || { echo "dup_ok: two names should run"; cat "$WORK/dup_ok.txt"; exit 1; }
n_dup=$((n_dup+1))
echo "DUP $n_dup/22 (two blocks, an include, a nested include, siblings, a reserved head; a rule and a link, four ways; a name in two stages, three ways; three of a link; five of a pack; the link path's words; the legal scene)"

echo "== 27. the lint phase (spec/08 amendment 2026-11-02, CHECKS.md §3): metisc --lint == goldens; --strict exits 1 on a finding"
# corpus/lint: lint_all.llp fires every lint code once (metispy
# tests/lang/test_closure.py's LINT program) and invariant-init from its
# #init lines; with its domain.yaml the manifest's exemptions (in, out,
# status) take two away; lint_twice.llp states stages and layers that its
# include states differently (stages-twice); the unit alone is clean;
# lint_checks.llp fires enter-equals-hold, and with lint_checks.yaml
# belief-in-safety and name-not-a-command (checks-open s-17e557f0).
# metispy's `python -m metis.lint` prints the same bytes (its
# test_closure diffs metisc on the D2 fixture; the renderings are one).
( cd "$ROOT/corpus/lint"
  for args in "lint_all.llp" "lint_all.llp --manifest domain.yaml" \
              "lint_twice.llp" "lint_twice_unit.llp" \
              "lint_checks.llp" "lint_checks.llp --manifest lint_checks.yaml"; do
    echo "== metisc --lint $args"
    "$ROOT/src/metisc" --lint $args
  done ) > "$WORK/lint.txt" 2>&1
diff -u "$ROOT/corpus/goldens/lint_goldens.txt" "$WORK/lint.txt"
if ( cd "$ROOT/corpus/lint" && "$ROOT/src/metisc" --lint lint_all.llp --strict ) > /dev/null 2>&1; then
  echo "--lint --strict exited 0 with findings"; exit 1
fi
( cd "$ROOT/corpus/lint" && "$ROOT/src/metisc" --lint lint_twice_unit.llp --strict ) > /dev/null
# a program that does not compile is not linted: its diagnostics, exit 2
if ( cd "$ROOT/corpus/diag" && "$ROOT/src/metisc" --lint diag_compile.llp ) > /dev/null 2>&1; then
  echo "--lint linted a program that does not compile"; exit 1
fi
echo "LINT 6 runs + strict + the refusal"

echo "== 28. include once (spec/00 §4): a unit met again is spliced once, where nothing is hidden on either way to it"
# corpus/once. Spliced once, the fired rows and the key the hand copy's: a diamond, an include written twice, one file reached
# from two directories by two texts of its path; corpus/dup's diamond too. Both kept: two files whose paths fold to one text
# (once_link: lk is a linked directory, so lk/../other.llp is real/other.llp; folding the text would drop one silently).
# Refused as before: a rule hidden on either way, above or at the include (once_hide_first is the one that matters: skipping
# the second splice would drop the hidden rule from the whole program with no error); a copy of the unit; a cycle.
n_once=0
( cd "$ROOT/corpus/once" && "$ROOT/src/metisc" --run once_copy.llp ) | sed 's/once_copy/once/' > "$WORK/once_copy.txt"
grep -q '^T 1 .*clean finish' "$WORK/once_copy.txt" || { echo "once_copy: the hand copy does not run"; cat "$WORK/once_copy.txt"; exit 1; }
for sc in diamond twice dirs; do
  ( cd "$ROOT/corpus/once" && "$ROOT/src/metisc" --run "once_$sc.llp" ) 2>&1 | sed "s/once_$sc/once/" | diff -u "$WORK/once_copy.txt" - \
    || { echo "once_$sc: not what the hand copy does"; exit 1; }
  n_once=$((n_once+1))
done
( cd "$ROOT/corpus/once" && "$ROOT/src/metisc" --keys manifest.txt ) > "$WORK/once_keys.txt"
[ "$(awk '$1=="K" && $2 ~ /^once_(diamond|twice|copy|dirs)$/ {print $3}' "$WORK/once_keys.txt" | sort -u | wc -l)" -eq 1 ] \
  && [ "$(awk '$1=="K" && $2 ~ /^once_(diamond|twice|copy|dirs)$/' "$WORK/once_keys.txt" | wc -l)" -eq 4 ] \
  || { echo "once: the diamond, the twice-written include, the two directories and the hand copy do not have one key"; cat "$WORK/once_keys.txt"; exit 1; }
n_once=$((n_once+1))
[ -L "$ROOT/corpus/once/lk" ] || { echo "once: corpus/once/lk is not a link: once_link would show nothing"; exit 1; }
( cd "$ROOT/corpus/once" && "$ROOT/src/metisc" --run once_link.llp ) > "$WORK/once_link.txt" 2>&1
grep '^T 1' "$WORK/once_link.txt" | grep 'say_here' | grep -q 'say_there' \
  || { echo "once_link: one of two files was taken for the other"; cat "$WORK/once_link.txt"; exit 1; }
n_once=$((n_once+1))
for s in hide_first:hiding-shadow hide_second:hiding-shadow hide_unit:hiding-shadow copied:rule-duplicate cycle:include-cycle; do
  name=${s%%:*}; code=${s##*:}
  ( cd "$ROOT/corpus/once" && "$ROOT/src/metisc" --diagnostics "once_$name.llp" ) > "$WORK/once_$name.txt" 2>&1 || true
  [ "$(grep -c '^error ' "$WORK/once_$name.txt")" -eq 1 ] && grep -q "^error $code " "$WORK/once_$name.txt" \
    || { echo "once_$name: not one $code"; cat "$WORK/once_$name.txt"; exit 1; }
  rc=0; ( cd "$ROOT/corpus/once" && "$ROOT/src/metisc" --run "once_$name.llp" ) > /dev/null 2>&1 < /dev/null || rc=$?
  [ "$rc" -ne 0 ] || { echo "once_$name: --run does not refuse it"; exit 1; }
  n_once=$((n_once+1))
done
( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --run dup_diamond.llp ) > "$WORK/once_dup.txt" 2>&1 < /dev/null \
  && ( cd "$ROOT/corpus/dup" && "$ROOT/src/metisc" --diagnostics dup_diamond.llp ) > "$WORK/once_dup_d.txt" 2>&1 \
  && ! grep -q '^error ' "$WORK/once_dup_d.txt" \
  || { echo "dup_diamond: a diamond is spliced once"; cat "$WORK/once_dup.txt" "$WORK/once_dup_d.txt"; exit 1; }
n_once=$((n_once+1))
echo "ONCE $n_once/11 (three spliced once as the hand copy; one key; two files behind one folded path kept; five refused; corpus/dup's diamond)"

echo "== 29. a derived guard narrows its variables: the grounder reads its answers, not its variables' product"
# corpus/narrow: ride's five variables are bound by trip(..), a bwd with a rule (narrow_derived) or the same answers as facts
# (narrow_facts). The wires are the same. Before, a derived guard was checked only at the leaf of the full product (24.3M
# combinations here; nina-narratives' offer.llp: 26 s of the ontology world's 37): bounded by a timeout, it must finish.
for f in derived facts; do
  ( cd "$ROOT/corpus/narrow" && timeout 30 "$ROOT/src/metisc" --wire "narrow_$f.llp" ) > "$WORK/narrow_$f.txt" \
    || { echo "narrow_$f: no wire within 30 s"; exit 1; }
done
diff -u "$WORK/narrow_facts.txt" "$WORK/narrow_derived.txt" || { echo "narrow: a derived guard grounds other events than its facts"; exit 1; }
[ "$(grep -c '^E ' "$WORK/narrow_derived.txt")" = 5 ] || { echo "narrow: not the five rides"; cat "$WORK/narrow_derived.txt"; exit 1; }
# narrow_cycle: the guard is a cyclic relation (reach over a ring with chords): its open query leaves the variant table
# for plain SLD (check.py's flaw rows made one), so the narrowing gives up at its budget and the type is enumerated
# as before; the wire is the closure's, written as facts
for f in narrow_cycle narrow_cycle_facts; do
  ( cd "$ROOT/corpus/narrow" && timeout 30 "$ROOT/src/metisc" --wire "$f.llp" ) > "$WORK/$f.txt" \
    || { echo "$f: no wire within 30 s"; exit 1; }
done
diff -u "$WORK/narrow_cycle_facts.txt" "$WORK/narrow_cycle.txt" || { echo "narrow_cycle: a cyclic guard grounds other events than its closure"; exit 1; }
echo "NARROW 5/5 (the derived guard's wire = its facts'; five rides; within the bound; a cyclic guard = its closure, within the bound)"

echo "== 30. a schema's own bound (metis-lang #3): a rule over the product of unbound types is refused by its name"
# corpus/bound/free.llp: a read-only premise that shares no variable (30^5 events). Before, a director with such a rule
# overflowed the stack while it was wired ("no wire: Stack overflow", no name). Now: refused at once, named, with
# its variables' sizes; the same rule bound by a narrower atom wires (27000 events); METIS_GROUND_SCHEMA_MAX moves the bound.
( cd "$ROOT/corpus/bound" && timeout 30 "$ROOT/src/metisc" --wire free.llp ) > "$WORK/bound_free.txt" 2>&1 \
  && { echo "bound: free_note wired, the bound did not refuse it"; exit 1; }
grep -q "ground-budget: free_note grounds more than 1000000 events over its variables (A: thing 30, B: place 30, C: thing 30, D: place 30, E: thing 30)" "$WORK/bound_free.txt" \
  || { echo "bound: free_note not refused by its name"; cat "$WORK/bound_free.txt"; exit 1; }
( cd "$ROOT/corpus/bound" && timeout 30 "$ROOT/src/metisc" --wire bound.llp ) > "$WORK/bound_ok.txt" \
  || { echo "bound: bound_note did not wire"; exit 1; }
[ "$(grep -c '^E ' "$WORK/bound_ok.txt")" = 27000 ] || { echo "bound: bound_note is not 27000 events"; exit 1; }
( cd "$ROOT/corpus/bound" && METIS_GROUND_SCHEMA_MAX=100 timeout 30 "$ROOT/src/metisc" --wire bound.llp ) > "$WORK/bound_low.txt" 2>&1 \
  && { echo "bound: METIS_GROUND_SCHEMA_MAX=100 did not refuse bound_note"; exit 1; }
echo "BOUND 3/3 (refused by name with sizes; the bound rule wires; the bound moves)"

echo "== 31. the rule wire (spec 21): rules matched against the state = the ground events"
# rules_check: every atom held, the matcher finds the whole event table in the normative order; then random states and
# firings, every tier and every seeded step the same. Over programs of each shape: links and quiescence, a weight port,
# a cyclic guard, many atoms of one predicate (mstress: past the index at 32 and back), the live fixtures, and
# corpus/types/home.llp, whose rooms and devices arrive at run time. At every step of a walk the matcher's candidates,
# before weighing, are also those of a fresh matcher on the same state: an over-match weighs 0 and would pass the rest.
"$CXX" -std=c++17 -O2 -I"$ROOT/runtime/include" "$ROOT/runtime/tools/rules_check.cpp" -o "$WORK/rules_check"
n=0
for f in $(ls "$ROOT"/corpus/*.llp "$ROOT"/corpus/narrow/*.llp "$ROOT"/corpus/bound/bound.llp \
           "$ROOT"/corpus/types/declared.llp); do
  ( cd "$(dirname "$f")" && "$ROOT/src/metisc" --wire "$f" ) > "$WORK/r.wire" 2>/dev/null || continue
  ( cd "$(dirname "$f")" && "$ROOT/src/metisc" --rules "$f" ) > "$WORK/r.rules" 2>/dev/null \
    || { echo "rules: $f has a ground wire and no rule wire"; exit 1; }
  "$WORK/rules_check" "$WORK/r.wire" "$WORK/r.rules" --walks 100 > "$WORK/r.out" 2>&1 \
    || { echo "rules: $f"; cat "$WORK/r.out"; exit 1; }
  n=$((n + 1))
done
[ "$n" -gt 0 ] || { echo "rules: no program compared"; exit 1; }
M="--members room=hall,study --members device=fan1 --members light=lamp1,lamp2 --members dimmer=dim1,dim2 --members heater=stove"
"$ROOT/src/metisc" --wire "$ROOT/corpus/types/home.llp" $M > "$WORK/t.wire"
"$ROOT/src/metisc" --rules "$ROOT/corpus/types/home.llp" > "$WORK/t.rules"
diff -u "$ROOT/runtime/fixtures/home.rules" "$WORK/t.rules" || { echo "types: the runtime's fixture is stale"; exit 1; }
"$WORK/rules_check" "$WORK/t.wire" "$WORK/t.rules" --walks 1000 $(echo "$M" | sed 's/--members/--member/g') \
  > "$WORK/t.out" 2>&1 || { cat "$WORK/t.out"; exit 1; }
# which of two like events is named: declared members first, then those that arrived, bytewise, in every type
"$ROOT/src/metisc" --rules "$ROOT/corpus/types/tie.llp" > "$WORK/e.rules"
"$ROOT/src/metisc" --wire "$ROOT/corpus/types/tie.llp" --members dev=zed,bea --members lamp=abe > "$WORK/e.wire"
"$WORK/rules_check" "$WORK/e.wire" "$WORK/e.rules" --walks 1000 --member dev=zed,bea --member lamp=abe \
  > "$WORK/e.out" 2>&1 || { cat "$WORK/e.out"; exit 1; }
# a static head that names one member twice: the rows say `the same one`, in format 2, which an older reader refuses
"$ROOT/src/metisc" --rules "$ROOT/corpus/types/kinds.llp" > "$WORK/k.rules"
"$ROOT/src/metisc" --wire "$ROOT/corpus/types/kinds.llp" --members ours=v1,v2 --members thing=t1 --members class=c1 > "$WORK/k.wire"
grep -qx 'M 2' "$WORK/k.rules" && grep -qx 'h \*ours =1' "$WORK/k.rules" && grep -qx 'M 1' "$WORK/t.rules" \
  || { echo "types: kinds.llp"; exit 1; }
"$WORK/rules_check" "$WORK/k.wire" "$WORK/k.rules" --walks 1000 --member ours=v1,v2 --member thing=t1 --member class=c1 \
  > "$WORK/k.out" 2>&1 || { cat "$WORK/k.out"; exit 1; }
"$ROOT/src/metisc" --wire "$ROOT/corpus/types/home.llp" > "$WORK/t.open" 2>&1 \
  && { echo "types: an open type was grounded"; exit 1; }
grep -q "type 'room' is open" "$WORK/t.open" || { cat "$WORK/t.open"; exit 1; }
for f in "$ROOT"/corpus/types/refused/*.llp; do
  "$ROOT/src/metisc" --rules "$f" > "$WORK/t.ref" 2>&1 && { echo "types: $f was not refused"; exit 1; }
  grep -qF "$(sed -n '1s/^% refused: //p' "$f")" "$WORK/t.ref" || { echo "types: $f"; cat "$WORK/t.ref"; exit 1; }
done
# a case says who is there, for its own run: the rule wire carries neither them nor what is said of them
"$ROOT/src/metisc" --run "$ROOT/corpus/types/case.llp" | grep -q '^Q rang(k2) 1/1$' || { echo "types: case.llp"; exit 1; }
"$ROOT/src/metisc" --rules "$ROOT/corpus/types/case.llp" > "$WORK/c.rules"
grep -q '^A free(T) 1$' "$WORK/c.rules" && ! grep -q 'k[12]' "$WORK/c.rules" || { cat "$WORK/c.rules"; exit 1; }
# what a program says under its interfaces, with no rule that reads it
"$ROOT/src/metisc" --rows "$ROOT/corpus/types/port.llp" > "$WORK/port.rows"
diff -u "$ROOT/corpus/goldens/port_rows.txt" "$WORK/port.rows"
# one verb over a base of two kinds of device, each kind under its class: `one` per kind (refused/kind_*.llp)
"$ROOT/src/metisc" --rows "$ROOT/corpus/types/devices.llp" > "$WORK/devices.rows"
diff -u "$ROOT/corpus/goldens/devices_rows.txt" "$WORK/devices.rows"
"$ROOT/src/metisc" --rows "$ROOT/corpus/types/declared.llp" > "$WORK/port.no" 2>&1 \
  && { echo "rows: a program with no interface gave some"; exit 1; }
grep -q "no interface is declared" "$WORK/port.no" || { cat "$WORK/port.no"; exit 1; }
# one desk, two agents (spec 21 §7): consent and outcome are written once over `act`, each agent puts its types under it
( cd "$ROOT/corpus/types/concern"
  set -- desk.llp --extension home.llp --extension bookings.llp
  "$ROOT/src/metisc" --rules "$@" > "$WORK/d.rules"
  "$ROOT/src/metisc" --wire "$@" --members act= --members switching=lamp_on --members unlocking=front_door \
    --members booking=dentist,flight > "$WORK/d.wire"
  "$ROOT/src/metisc" --rules desk.llp --extension forgot.llp > "$WORK/d.ref" 2>&1 \
    && { echo "concern: an agent that says nothing of its acts was taken"; exit 1; }
  grep -qF "$(sed -n '1s/^% refused: //p' forgot.llp)" "$WORK/d.ref" || { cat "$WORK/d.ref"; exit 1; } ) || exit 1
"$WORK/rules_check" "$WORK/d.wire" "$WORK/d.rules" --walks 1000 --member switching=lamp_on --member unlocking=front_door \
  --member booking=dentist,flight > "$WORK/d.out" 2>&1 || { cat "$WORK/d.out"; exit 1; }
[ "$(grep -c '^R ' "$WORK/d.rules")" = 8 ] || { echo "concern: not the desk's eight rules"; exit 1; }
echo "RULES $n programs = their ground wires; types $(ls "$ROOT"/corpus/types/refused/*.llp | wc -l) refused as written"

echo "== 32. a pred's marks (spec 00 §pred, spec 21): carried, never read by the language"
# corpus/marks/marks.llp: its wire and its rule wire are those of the same program with its marks taken out; its
# pretty form keeps them (the unit key moves with a mark); @w on a pred is refused; an undeclared name in a mark is
# mark-name-unknown (gate 11's fixture row)
( cd "$ROOT/corpus/marks"
  sed -E 's/ @[A-Za-z][A-Za-z0-9_-]*(\([^)]*\))?//g' marks.llp > "$WORK/unmarked.llp"
  grep -q '@' "$WORK/unmarked.llp" && { echo "marks: the strip left a mark"; exit 1; }
  for k in --wire --rules; do
    "$ROOT/src/metisc" $k marks.llp | grep -v '^#' > "$WORK/marked$k.out"
    "$ROOT/src/metisc" $k "$WORK/unmarked.llp" | grep -v '^#' > "$WORK/unmarked$k.out"
    [ -s "$WORK/marked$k.out" ] && cmp "$WORK/marked$k.out" "$WORK/unmarked$k.out" \
      || { echo "marks: $k differs with marks"; exit 1; }
  done
  sed 's/: w @kept @held\./: w @kept @w 2./' marks.llp > "$WORK/marks_w.llp"
  "$ROOT/src/metisc" --wire "$WORK/marks_w.llp" > "$WORK/marks_w.out" 2>&1 && { echo "marks: @w on a pred was taken"; exit 1; }
  grep -q "are marks of a rule or a link, not of a pred" "$WORK/marks_w.out" || { cat "$WORK/marks_w.out"; exit 1; }
  sed 's/: w @kept @held\./: w @kept @held @kept./' marks.llp > "$WORK/marks_2.llp"
  "$ROOT/src/metisc" --wire "$WORK/marks_2.llp" > "$WORK/marks_2.out" 2>&1 && { echo "marks: a repeated mark was taken"; exit 1; }
  grep -q "the mark @kept twice" "$WORK/marks_2.out" || { cat "$WORK/marks_2.out"; exit 1; } ) || exit 1
echo "MARKS carried; the program the same without them; @w on a pred refused; a mark repeated refused"

echo "== 33. the prune (spec 21 §11): a member nothing gives costs nothing; given, it is back"
# corpus/prune: humidifying is under ported, and --given ported= gives none of it. Its wire is the wire of without.llp,
# the program written without it; given (ported=humidifying), the wire is prune.llp's own. The rows file gives it too.
( cd "$ROOT/corpus/prune" || exit 1
  "$ROOT/src/metisc" --wire without.llp > "$WORK/prune_without.out"
  "$ROOT/src/metisc" --wire prune.llp > "$WORK/prune_all.out"
  "$ROOT/src/metisc" --wire prune.llp --given ported= > "$WORK/prune_none.out"
  "$ROOT/src/metisc" --wire prune.llp --given ported=humidifying > "$WORK/prune_given.out"
  cmp "$WORK/prune_without.out" "$WORK/prune_none.out" || { echo "prune: not given, the wire is not the program's without it"; exit 1; }
  cmp "$WORK/prune_all.out" "$WORK/prune_given.out" || { echo "prune: given, the wire is not the program's own"; exit 1; }
  cmp -s "$WORK/prune_all.out" "$WORK/prune_none.out" && { echo "prune: CONTROL: nothing was dropped"; exit 1; }
  grep -q 'humidifying' "$WORK/prune_none.out" && { echo "prune: humidifying is still in the wire"; exit 1; }
  "$ROOT/src/metisc" --rows prune.llp --given ported= > "$WORK/prune_rows.out" 2>&1
  grep -q 'humidifying' "$WORK/prune_rows.out" && { echo "prune: a row of humidifying is still in --rows"; exit 1; }
  # chain.llp: chores is needed for a kept event's row (cleaning under procedure through it), mowing is not: chores is
  # kept and named, mowing dropped; the wire is chain_without.llp's (the program written without mowing)
  "$ROOT/src/metisc" --wire chain.llp --given ported= > "$WORK/chain_none.out" 2> "$WORK/chain_none.err"
  "$ROOT/src/metisc" --wire chain_without.llp > "$WORK/chain_without.out"
  cmp "$WORK/chain_without.out" "$WORK/chain_none.out" || { echo "prune: chain: not the program written without mowing"; exit 1; }
  grep -q '^warning prune-kept: prune_chain: kept, for a row a kept event needs: chores (above(cleaning, procedure))$' "$WORK/chain_none.err" \
    || { echo "prune: chain: chores not kept by name"; cat "$WORK/chain_none.err"; exit 1; }
  # tree/: a composition whose member's port is over a tree of device kinds (every leaf with its is_a) and acts on two:
  # given: {ported: [ports]} reaches the classes of the kinds it uses (heating through k_my_heater's parent), and
  # humidifying, whose kind it never uses, is pruned. CONVERSE: a row acting on k_humid, and nothing is pruned.
  rm -rf "$WORK/tree_img" "$WORK/tree_conv" "$WORK/tree_conv_img"
  METIS_HOME="$ROOT" "$ROOT/src/metisc" --link tree/composition.yaml -o "$WORK/tree_img" > /dev/null 2>&1 || { echo "prune: tree: no image"; exit 1; }
  grep -q '"pruned": \["humidifying"\]' "$WORK"/tree_img/*/members/g/sidecar.json \
    || { echo "prune: tree: not humidifying alone pruned"; grep pruned "$WORK"/tree_img/*/members/g/sidecar.json; exit 1; }
  cp -r tree "$WORK/tree_conv" && sed -i 's/^h warm begin \*k_my_heater$/&\nh dry begin *k_humid/' "$WORK/tree_conv/g/port.rows"
  METIS_HOME="$ROOT" "$ROOT/src/metisc" --link "$WORK/tree_conv/composition.yaml" -o "$WORK/tree_conv_img" > /dev/null 2>&1 || { echo "prune: tree converse: no image"; exit 1; }
  grep -q '"pruned"' "$WORK"/tree_conv_img/*/members/g/sidecar.json && { echo "prune: tree: CONVERSE: a used kind's class was pruned"; exit 1; }
  true ) || exit 1
echo "PRUNE a member not given: the program written without it; given: the program's own; CONTROL: something dropped; a member a kept row needs is kept, by name, the rest dropped; a port over a tree reaches only the classes of the kinds it uses"

echo "== 34. ~p, the other member of a pair (spec/00 §5b): sugar at the source, nothing of it in the program"
# corpus/negation: sugar.llp and hand.llp are one program, the second with each ~p written $q by hand; pack.llp over
# base.llp reads the base's pairs, pack_hand.llp the same by hand; tuples.llp reads pairs over types (spec/00 §5a),
# ~p(X, Y) as $q(X, Y), tuples_hand.llp the same by hand. Equal: the canonical key, the IR and the seeded
# traces (the manifest, case names masked), the ground wire, the rule wire, the sidecar and the lint. The pretty
# printer keeps ~ (roundtrip). CONTROL: a ~ read as the member itself ($lit for ~lit) is another program. Refused:
# every way a ~ names no pair (refusals.llp, its golden), ~$p, ~ over a type premise and ~ in a head (the parser);
# a pair over types: its members over other types, its sum moved at one tuple, ~ with another number of arguments
# (tuples_refused.llp); its init holding other than the sum at a tuple that holds a member (tuples_init.llp, --lint).
( cd "$ROOT/corpus/negation"
  M="$ROOT/src/metisc"
  "$M" --roundtrip manifest.txt > /dev/null || { echo "negation: roundtrip"; exit 1; }
  "$M" --keys manifest.txt > "$WORK/neg_keys.txt" 2>&1
  for p in "sugar hand" "pack pack-hand" "tuples tuples-hand"; do
    set -- $p
    a=$(awk -v c="$1" '$1=="K" && $2==c {print $3}' "$WORK/neg_keys.txt")
    b=$(awk -v c="$2" '$1=="K" && $2==c {print $3}' "$WORK/neg_keys.txt")
    [ -n "$a" ] && [ "$a" = "$b" ] || { echo "negation: key $1 != $2"; exit 1; }
  done
  "$M" manifest.txt > "$WORK/neg_ir.txt"
  for c in sugar hand pack pack-hand tuples tuples-hand; do
    awk -v c="$c" '$1=="C" {f = ($2==c)} f' "$WORK/neg_ir.txt" | sed "s/\b$c\b/CASE/g" > "$WORK/neg_ir_$c.txt"
  done
  cmp "$WORK/neg_ir_sugar.txt" "$WORK/neg_ir_hand.txt" || { echo "negation: IR sugar != hand"; exit 1; }
  cmp "$WORK/neg_ir_pack.txt" "$WORK/neg_ir_pack-hand.txt" || { echo "negation: IR pack != pack-hand"; exit 1; }
  cmp "$WORK/neg_ir_tuples.txt" "$WORK/neg_ir_tuples-hand.txt" || { echo "negation: IR tuples != tuples-hand"; exit 1; }
  [ "$(wc -l < "$WORK/neg_ir_sugar.txt")" -gt 50 ] || { echo "negation: IR: nothing compared"; exit 1; }
  for flag in --wire --rules --sidecar --lint; do
    for p in "sugar hand" "tuples tuples_hand"; do
      set -- $p
      "$M" $flag "$1.llp" 2>&1 | sed "s/$2/CASE/g; s/$1/CASE/g" > "$WORK/neg_s.out"
      "$M" $flag "$2.llp" 2>&1 | sed "s/$2/CASE/g; s/$1/CASE/g" > "$WORK/neg_h.out"
      cmp "$WORK/neg_s.out" "$WORK/neg_h.out" || { echo "negation: $flag $1 != $2"; exit 1; }
    done
  done
  sed 's/~lit/$lit/' sugar.llp > "$WORK/neg_control.llp" && cp pairs.llp "$WORK/"
  "$M" --wire sugar.llp > "$WORK/neg_s.out"
  ( cd "$WORK" && "$M" --wire neg_control.llp ) > "$WORK/neg_c.out"
  cmp -s "$WORK/neg_s.out" "$WORK/neg_c.out" && { echo "negation: CONTROL: ~lit read as \$lit is the same program"; exit 1; }
  "$M" refusals.llp > "$WORK/neg_refusals.txt" 2>&1 && { echo "negation: refusals.llp compiled"; exit 1; }
  for f in parse_dollar.llp parse_type.llp parse_head.llp; do
    "$M" "$f" >> "$WORK/neg_refusals.txt" 2>&1 && { echo "negation: $f parsed"; exit 1; }
  done
  "$M" tuples_refused.llp >> "$WORK/neg_refusals.txt" 2>&1 && { echo "negation: tuples_refused.llp compiled"; exit 1; }
  "$M" --lint tuples_init.llp 2>&1 | grep -A2 '^error' >> "$WORK/neg_refusals.txt"
  diff -u "$ROOT/corpus/goldens/negation_refusals.txt" "$WORK/neg_refusals.txt" || exit 1
  true ) || exit 1
echo "NEGATION ~p: one program with \$q by hand (key, IR, traces, wires, sidecar, lint), a pack's over its base's pairs; CONTROL: ~p read as \$p differs; every non-pair refused with its words"

echo "ALL GATES GREEN"
