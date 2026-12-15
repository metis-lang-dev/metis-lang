// SPDX-License-Identifier: Apache-2.0
// A rule wire against the ground wire of the same program (spec 21).
//
//   rules_check PROGRAM.wire PROGRAM.rules [--walks N] [--steps N]
//               [--member TYPE=a,b ...]
//
//   --member   a program with open types: the ground wire was made over these
//              (metisc --wire --members), the rule program meets them as they
//              arrive
//
//   whole    every atom of the ground program held: the matcher must find the
//            whole event table, each event the same, in the normative order
//   asked    `instances`: what a rule can ever do under given values
//   walks    random states and random firings, every tier compared (events,
//            weights, order); the same seed then samples the same trace
//
// Exits nonzero on the first difference.
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <random>

#include "metis/live.hpp"
#include "canon_of.hpp"

using namespace metis;
using Clock = std::chrono::steady_clock;

static double ms(Clock::time_point a) {
    return std::chrono::duration<double, std::milli>(Clock::now() - a).count();
}
static long rss_kb() {
    std::ifstream in("/proc/self/status");
    for (std::string l; std::getline(in, l);)
        if (l.rfind("VmRSS:", 0) == 0) return std::stol(l.substr(6));
    return 0;
}

static LoadedProgram load(const char* path) {
    std::ifstream in(path);
    LoadedProgram lp = load_program(in);
    if (!lp.ok) {
        std::fprintf(stderr, "%s: %s\n", path, lp.error.c_str());
        std::exit(2);
    }
    return lp;
}

static std::string describe(const Live& l, int i) {
    const Event& e = l.program().program.events[i];
    return e.name + " " + std::to_string(e.stage) + ">" + std::to_string(e.post) + " " +
           canonical::body_of(e, l.program().atoms);
}

struct Compare {
    Live &a, &b;
    long tiers = 0, events = 0;
    void operator()(const char* what, const std::vector<std::pair<int, double>>& x,
                    const std::vector<std::pair<int, double>>& y) {
        ++tiers;
        events += static_cast<long>(x.size());
        for (size_t k = 0; k < std::max(x.size(), y.size()); ++k) {
            const std::string s = k < x.size() ? describe(a, x[k].first) : "(nothing)";
            const std::string t = k < y.size() ? describe(b, y[k].first) : "(nothing)";
            if (s == t && x[k].second == y[k].second) continue;
            std::printf("DIFFERENT %s: place %zu of %zu / %zu\n  ground %s\n  rules  %s\n", what, k,
                        x.size(), y.size(), s.c_str(), t.c_str());
            std::exit(1);
        }
    }
};

int main(int argc, char** argv) {
    if (argc < 3) return std::fprintf(stderr, "rules_check WIRE RULES [--walks N] [--steps N]\n"), 2;
    int walks = 200, steps = 60;
    std::string members;
    std::vector<std::pair<std::string, std::string>> arriving;
    for (int i = 3; i + 1 < argc; i += 2) {
        if (!std::strcmp(argv[i], "--walks")) walks = std::atoi(argv[i + 1]);
        else if (!std::strcmp(argv[i], "--steps")) steps = std::atoi(argv[i + 1]);
        else if (!std::strcmp(argv[i], "--member")) {
            const std::string s = argv[i + 1];
            std::istringstream names(s.substr(s.find('=') + 1));
            for (std::string m; std::getline(names, m, ',');) {
                members += "member " + s.substr(0, s.find('=')) + " " + m + "\n";
                arriving.emplace_back(s.substr(0, s.find('=')), m);
            }
        } else return std::fprintf(stderr, "unknown %s\n", argv[i]), 2;
    }
    long m0 = rss_kb();
    auto t0 = Clock::now();
    LoadedProgram rp = load(argv[2]);
    const std::vector<std::string> stages = rp.program.stage_names;
    const size_t n_rules = rp.rules->rules.size();
    Live rules(std::move(rp));
    std::printf("rules   %zu rules, loaded in %.1f ms, %ld KB\n", n_rules, ms(t0), rss_kb() - m0);
    m0 = rss_kb();
    t0 = Clock::now();
    LoadedProgram gp = load(argv[1]);
    const double loaded = ms(t0);
    gp.program.stage_names = stages;
    std::vector<int> canon = canon_of(gp);
    const size_t n = gp.program.events.size();
    Live ground(std::move(gp), canon);
    std::printf("ground  %zu events, loaded in %.1f ms, %ld KB\n", n, loaded, rss_kb() - m0);

    // the atoms the walks draw from: what some event needs
    std::set<std::string> needs, all;
    const Interner& at = ground.program().atoms;
    for (const Event& e : ground.program().program.events) {
        for (const auto* side : {&e.consume, &e.persist})
            for (const auto& [a, k] : *side) needs.insert(at.names[a]), all.insert(at.names[a]);
        for (const auto& [a, k] : e.produce) all.insert(at.names[a]);
    }
    const std::vector<std::string> pool(needs.begin(), needs.end());
    auto state = [](const Live& l) {         // the snapshot, but for the arrived members
        std::istringstream in(l.snapshot());
        std::string out;
        for (std::string line; std::getline(in, line);)
            if (line.rfind("member ", 0)) out += line + "\n";
        return out;
    };
    // what the program starts with: the members bring theirs, and take it away
    const std::string bare = state(rules);
    for (const auto& [t, m] : arriving) rules.arrive(t, m);
    if (state(ground) != state(rules))
        return std::printf("DIFFERENT start:\n%s/\n%s", state(ground).c_str(), state(rules).c_str()), 1;
    for (const auto& [t, m] : arriving) rules.leave(m);
    if (state(rules) != bare) return std::printf("DIFFERENT once all have left:\n%s", state(rules).c_str()), 1;

    std::mt19937_64 rng(1);
    Compare same{ground, rules};
    double tg = 0, tr = 0, worst = 0;
    long compared = 0, raw_compared = 0;
    std::set<std::string> fired;
    for (int w = 0; w < walks; ++w) {
        std::string snap = "metis-live 1\nstage " + stages[rng() % stages.size()] +
                           "\nquiet -\nrng " + std::to_string(w) + "\nfired 0\n";
        const int held = std::vector<int>{5, 20, 60, 150}[rng() % 4];
        for (int k = 0; k < held && !pool.empty(); ++k)
            snap += "count " + pool[rng() % pool.size()] + " " + std::to_string(rng() % 4 ? 1 : 2) + "\n";
        ground.restore(snap);
        rules.restore(snap + members);
        for (int s = 0; s < steps; ++s) {
            t0 = Clock::now();
            const auto x = ground.enabled();
            tg += ms(t0);
            t0 = Clock::now();
            const auto y = rules.enabled();
            const double d = ms(t0);
            tr += d;
            worst = std::max(worst, d);
            ++compared;
            same("tier", x, y);
            { // the incremental matcher's raw candidates = a fresh matcher's, from nothing, on the same state
                LoadedProgram fp = load(argv[2]);
                Live fresh(std::move(fp));
                fresh.restore(rules.snapshot());
                for (int tier = 0; tier < kTiers; ++tier) {
                    std::vector<int> a, b;
                    rules.candidates(rules.stage(), tier, rules.counts(), a);
                    fresh.candidates(fresh.stage(), tier, fresh.counts(), b);
                    std::vector<std::string> na, nb;
                    for (int i : a) na.push_back(rules.program().program.events[i].name);
                    for (int i : b) nb.push_back(fresh.program().program.events[i].name);
                    ++raw_compared;
                    if (na != nb) {
                        std::printf("DIFFERENT raw candidates, tier %d: %zu incremental, %zu fresh\n", tier, na.size(), nb.size());
                        for (auto& q : na) if (std::find(nb.begin(), nb.end(), q) == nb.end()) std::printf("  only incremental %s\n", q.c_str());
                        for (auto& q : nb) if (std::find(na.begin(), na.end(), q) == na.end()) std::printf("  only fresh %s\n", q.c_str());
                        return 1;
                    }
                }
            }
            LiveEvent e, f;
            const StepResult r = ground.step(&e);
            if (r != rules.step(&f) || e.name != f.name || e.p != f.p ||
                state(ground) != state(rules))
                return std::printf("DIFFERENT step: %s / %s\n", e.name.c_str(), f.name.c_str()), 1;
            if (r != StepResult::Fired) break;
            fired.insert(e.name.substr(0, e.name.find('[')));
        }
    }
    std::printf("raw     %ld tiers: incremental = fresh\n", raw_compared);
    std::printf("walks   %d, %ld tiers, %ld events enabled, %zu rules fired: the same\n"
                "        a tier takes %.4f ms ground, %.4f ms by rules (slowest %.2f); "
                "%zu events met, %ld KB in all\n",
                walks, same.tiers, same.events, fired.size(), tg / std::max(compared, 1L), tr / std::max(compared, 1L), worst,
                rules.program().program.events.size(), rss_kb());

    // members that come and go while the matcher remembers what it found, against one that never saw anything before
    if (!arriving.empty()) {
        long alike = 0;
        auto remembered = [&] {
            Live anew(load(argv[2]));
            anew.restore(rules.snapshot());
            Compare now{anew, rules};
            now("remembered", anew.enabled(), rules.enabled());
            alike += now.events;
        };
        std::string nobody = "metis-live 1\nstage " + stages[0] + "\nquiet -\nrng 1\nfired 0\n";
        rules.restore(nobody);
        long came = 0, went = 0;
        for (int k = 0; k < walks * 3; ++k) {
            const auto& [t, m] = arriving[rng() % arriving.size()];
            const auto here = rules.arrived();
            if (std::find(here.begin(), here.end(), std::make_pair(t, m)) == here.end()) {
                rules.arrive(t, m);
                ++came;
            } else if (rng() % 3 == 0) {     // what is held of it goes first, as a host must
                std::vector<std::string> off;
                for (const auto& [a, c] : rules.named_counts())
                    if (("," + a.substr(a.find('(') + 1, a.size() - a.find('(') - 2) + ",").find("," + m + ",") != std::string::npos)
                        off.push_back("-" + a + " " + std::to_string(c));
                rules.apply(off);
                rules.arrive(t, m);          // again, alike: nothing changes
                try { rules.leave(m); ++went; } catch (const std::invalid_argument&) {}   // it brought something
            }
            try { rules.apply({"+" + pool[rng() % pool.size()]}); } catch (const std::invalid_argument&) {}  // of one not here
            remembered();
            if (rng() % 2) rules.step();
            if (rng() % 8 == 0) rules.restore(rules.snapshot());
            if (k % 50 == 49) rules.reset();
            remembered();
        }
        for (const auto& [t, m] : arriving) rules.arrive(t, m);      // all here again, for what follows
        std::printf("churn   %ld came, %ld went, %ld events enabled: the same\n", came, went, alike);
    }

    Counts ca, cb;
    for (const auto& s : all) {
        const Atom a = const_cast<Interner&>(at).get(s);
        ca.emplace_back(a, 9);
        cb.emplace_back(const_cast<Interner&>(rules.program().atoms).get(s), 9);
    }
    std::sort(ca.begin(), ca.end());
    std::sort(cb.begin(), cb.end());
    t0 = Clock::now();
    for (size_t s = 0; s < stages.size(); ++s)
        for (int tier = 0; tier < kTiers; ++tier) {
            std::vector<int> x, y;
            ground.candidates(static_cast<int>(s), tier, ca, x);
            rules.candidates(static_cast<int>(s), tier, cb, y);
            std::vector<std::pair<int, double>> xs, ys;
            for (int i : x) xs.emplace_back(i, 1.0);
            for (int i : y) ys.emplace_back(i, 1.0);
            same("whole", xs, ys);
        }
    const size_t met = rules.program().program.events.size();
    std::printf("whole   %zu events of %zu, in order: the same (%.0f ms)\n", met, n, ms(t0));
    if (met != n) return 1;

    // what each rule can ever do, asked of both wires: all of it, then with each variable given
    t0 = Clock::now();
    size_t asked = 0, named = 0;
    auto ask = [&](const std::string& rule, const std::map<std::string, std::string>& given) {
        std::vector<std::string> x;
        try { x = ground.instances(rule, given, 0); } catch (const std::invalid_argument&) {}  // no event at all
        const auto y = rules.instances(rule, given, 0);
        if (x != y) {
            std::printf("DIFFERENT instances of %s: %zu / %zu\n", rule.c_str(), x.size(), y.size());
            std::exit(1);
        }
        ++asked;
        named += x.size();
        return x;
    };
    for (const Rule& r : rules.matcher()->rules().rules) {
        const auto names = ask(r.name, {});
        if (names.empty()) continue;
        for (int k = 0; k < 2; ++k) {        // the values of one event of it, one at a time and together
            const std::string& e = names[rng() % names.size()];
            std::map<std::string, std::string> all_of;
            std::istringstream vs(e.substr(std::min(e.size(), r.name.size() + 1)));
            for (std::string v; std::getline(vs, v, ',');) {
                if (!v.empty() && v.back() == ']') v.pop_back();
                const size_t q = v.find('=');
                if (q == std::string::npos) continue;
                all_of[v.substr(0, q)] = v.substr(q + 1);
                ask(r.name, {{v.substr(0, q), v.substr(q + 1)}});
            }
            ask(r.name, all_of);
        }
    }
    std::printf("asked   %zu questions of the rules, %zu instances: the same (%.0f ms)\n", asked, named, ms(t0));
    return 0;
}
