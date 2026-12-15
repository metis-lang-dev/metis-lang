// SPDX-License-Identifier: Apache-2.0
// The artifact loader — the product API for consuming a compiled
// ground program (the same wire gen_goldens.py emits: N/E/I/S
// records). BT.cpp's XML-loading analog: python compiles and
// certifies, C++ loads and runs. golden.hpp keeps its own frozen
// copy of this parsing (it is the conformance harness and must not
// share fate with product code); the fw smoke gate pins this one
// against analytic values.
#pragma once

#include <istream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "metis/kernel.hpp"
#include "metis/registry.hpp"
#include "metis/rules.hpp"

namespace metis {

struct LoadedProgram {
    Program program;
    std::vector<WeightRef> refs;     // parallel to program.events
    int steps = 0;                   // horizon carried by the artifact
    Interner atoms;
    // the B port manifest — what the artifact requires the consuming
    // registry to bind (fw.Evaluator._validate parity); empty on
    // conformance goldens, populated on product artifacts
    // (kernel/wire.py emit_artifact)
    std::vector<std::string> ports_in, ports_out, ports_guard,
        ports_weight;
    // a rule wire's rules (metisc --rules, its M record): `program` then
    // starts with no events, and the Matcher adds the ones it meets
    std::unique_ptr<RuleSet> rules;
    std::unique_ptr<Sha256> rule_body;       // its key's body (program_key.hpp)
    bool ok = false;
    std::string error;
};

// Reads one program (N header through the records that follow it);
// stops before any non-program record. Returns ok=false with a
// message on malformed input — loading is admission's last gate.
// `events_hint`: the event count when the caller knows it (the
// sidecar's), so the event table and its weight refs are allocated
// once at their size: grown by doubling they keep up to twice it, and
// both the old and the new table at the last growth (a 170 000-event
// program: 61 MB of tables at the peak for 31 MB of events).
inline LoadedProgram load_program(std::istream& in,
                                  size_t events_hint = 0) {
    LoadedProgram lp;
    if (events_hint) {
        lp.program.events.reserve(events_hint);
        lp.refs.reserve(events_hint);
    }
    bool seen_n = false;
    uint32_t table = 0;                      // the guard table being read
    std::string line;
    // an event's atom lists, parsed here and copied out at their size
    std::vector<std::pair<Atom, int>> scratch[3];
    while (in.peek() != EOF) {
        std::streampos pos = in.tellg();
        if (!std::getline(in, line)) break;
        if (line.empty() || line[0] == '#') continue;
        std::istringstream ls(line);
        std::string tag;
        ls >> tag;
        if (lp.rules && tag != "I" && tag != "S") canonical::line(*lp.rule_body, line);
        if (tag == "N") {
            if (seen_n) {                    // next program starts
                in.seekg(pos);
                break;
            }
            seen_n = true;
            int n;
            ls >> n >> lp.program.init_stage;
            lp.program.stage_names.assign(n, "");
        } else if (tag == "E" || (tag == "F" && !lp.rules)) {   // F: a link marked `@first`
            Event e;
            e.first = tag == "F";
            WeightRef ref;
            ls >> e.stage >> e.post >> e.weight >> e.name;
            std::string tok;
            int sec = 0;                     // 1=c 2=o 3=p 4=w
            for (auto& s : scratch) s.clear();
            while (ls >> tok) {
                if (tok == ";") { sec = 0; continue; }
                if (sec == 0) {
                    sec = tok == "c" ? 1 : tok == "o" ? 2
                        : tok == "p" ? 3 : 4;
                    if (sec == 4) {
                        int compl_;
                        ls >> ref.factor >> compl_;
                        ref.complement = compl_ != 0;
                    }
                    continue;
                }
                if (sec == 4) {
                    ref.args.push_back(tok);
                    continue;
                }
                int n;
                std::string a = tok;
                ls >> n;
                scratch[sec - 1].emplace_back(lp.atoms.get(a), n);
            }
            e.consume.assign(scratch[0].begin(), scratch[0].end());
            e.produce.assign(scratch[1].begin(), scratch[1].end());
            e.persist.assign(scratch[2].begin(), scratch[2].end());
            lp.program.events.push_back(std::move(e));
            lp.refs.push_back(std::move(ref));
        } else if (tag == "I") {
            std::string a;
            int n;
            std::map<Atom, int> init;
            while (ls >> a >> n) init[lp.atoms.get(a)] = n;
            lp.program.init.assign(init.begin(), init.end());
        } else if (tag == "S") {
            ls >> lp.steps;
        } else if (tag == "B") {             // port-manifest record
            std::string kind, name;
            ls >> kind >> name;
            if (kind == "in") lp.ports_in.push_back(name);
            else if (kind == "out") lp.ports_out.push_back(name);
            else if (kind == "guard") lp.ports_guard.push_back(name);
            else if (kind == "weight") lp.ports_weight.push_back(name);
            else if (kind == "needs" && name == "first") {}   // what a runtime must know to run it
            else {
                lp.error = "unknown port kind '" + kind + "'";
                return lp;
            }
        } else if (tag == "M") {
            int version = 0;
            ls >> version;
            if (version != 1 && version != 2) {
                lp.error = "rule wire version " + std::to_string(version) + ": this runtime reads 1 and 2";
                return lp;
            }
            lp.rules = std::make_unique<RuleSet>();
            lp.rule_body = std::make_unique<Sha256>();
        } else if (tag == "G" && lp.rules) {
            for (auto& s : lp.program.stage_names) ls >> s;
        } else if (lp.rules && read_rule_record(tag, ls, *lp.rules, table)) {
        } else {                             // expectation/other record
            in.seekg(pos);
            break;
        }
    }
    if (!seen_n) {
        lp.error = "no program record (N) found";
        return lp;
    }
    if (lp.rules) lp.rules->link();
    // no hint, or a wrong one: the tables at their size all the same
    lp.program.events.shrink_to_fit();
    lp.refs.shrink_to_fit();
    lp.ok = true;
    return lp;
}

inline LoadedProgram load_program(const std::string& text) {
    std::istringstream in(text);
    return load_program(in);
}

}  // namespace metis
