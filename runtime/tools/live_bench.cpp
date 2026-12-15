// SPDX-License-Identifier: Apache-2.0
// What a served program costs: a wire (ground or rules) driven through recorded cases, timed.
//
//   live_bench WIRE [--stages RULES] [--passes N] [--together N] CASE.repl ...
//
//   a case     its `assert A [n]`, `retract A [n]` and `run N` lines, from the program's start; each `run` is one
//              question to the program, timed from the first step to quiescence
//   --stages   a ground wire has no stage names: take them from the same program's rule wire
//   --member TYPE=a,b  a rule wire's members of an open type, there from the start (a ground wire is made over them:
//              metisc --wire --members TYPE=a,b)
//   --together N cases at once, one situation: their rows first, then one question; how the cost grows with the state
//   passes     the first is cold (no event met yet), the others warm
//
// Both forms of one program print the same `steps` and `states`: the same work was done.
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <sstream>

#include "canon_of.hpp"

using namespace metis;
using Clock = std::chrono::steady_clock;

static double us(Clock::time_point a) {
    return std::chrono::duration<double, std::micro>(Clock::now() - a).count();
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

struct Pass {
    std::vector<double> runs;        // one a question
    long steps = 0;
    uint64_t states = 1469598103934665603ull;
    double tells = 0;                // the host's rows
    size_t atoms = 0;                // the most the state held
};

int main(int argc, char** argv) {
    if (argc < 3) return std::fprintf(stderr, "live_bench WIRE [--stages RULES] [--passes N] CASE...\n"), 2;
    int passes = 20;
    size_t together = 1;
    const char* stages = nullptr;
    std::vector<std::pair<std::string, std::string>> members;
    std::vector<std::vector<std::string>> cases;
    for (int i = 2; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--passes")) passes = std::atoi(argv[++i]);
        else if (!std::strcmp(argv[i], "--together")) together = std::atoi(argv[++i]);
        else if (!std::strcmp(argv[i], "--stages")) stages = argv[++i];
        else if (!std::strcmp(argv[i], "--member")) {
            const std::string m = argv[++i];
            std::istringstream names(m.substr(m.find('=') + 1));
            for (std::string n; std::getline(names, n, ',');) members.emplace_back(m.substr(0, m.find('=')), n);
        }
        else {
            std::ifstream in(argv[i]);
            cases.emplace_back();
            for (std::string l; std::getline(in, l);)
                if (l.rfind("assert ", 0) == 0) cases.back().push_back("+" + l.substr(7));
                else if (l.rfind("retract ", 0) == 0) cases.back().push_back("-" + l.substr(8));
                else if (l.rfind("run", 0) == 0) cases.back().push_back("run");
        }
    }
    if (together > 1) {
        std::vector<std::vector<std::string>> big;
        for (size_t i = 0; i < cases.size(); ++i) {
            if (i % together == 0) big.emplace_back();
            for (const std::string& l : cases[i])
                if (l[0] == '+') big.back().push_back(l);
        }
        for (auto& c : big) c.push_back("run");
        cases = std::move(big);
    }
    const long m0 = rss_kb();
    auto t0 = Clock::now();
    LoadedProgram lp = load(argv[1]);
    std::vector<int> canon;
    if (!lp.rules) {
        if (stages) lp.program.stage_names = load(stages).program.stage_names;
        canon = canon_of(lp);
    }
    const bool rules = lp.rules != nullptr;
    Live live(std::move(lp), canon);
    if (rules)
        for (const auto& [t, m] : members) live.arrive(t, m);
    std::printf("load    %.1f ms, %ld KB\n", us(t0) / 1000, rss_kb() - m0);

    auto pass = [&] {
        Pass p;
        for (const auto& c : cases) {
            live.reset();
            live.seed(1);
            std::vector<std::string> rows;
            for (const std::string& l : c) {
                if (l != "run") {
                    rows.push_back(l);
                    continue;
                }
                auto t = Clock::now();
                live.apply(rows);
                p.tells += us(t);
                p.atoms = std::max(p.atoms, live.counts().size());
                rows.clear();
                t = Clock::now();
                for (int k = 0; k < 4000 && live.step() == StepResult::Fired; ++k) ++p.steps;
                p.runs.push_back(us(t));
                std::istringstream snap(live.snapshot());   // the state, not who is there: a ground wire has no members
                for (std::string l; std::getline(snap, l);)
                    if (l.rfind("member ", 0))
                        for (char ch : l + "\n") p.states = (p.states ^ static_cast<unsigned char>(ch)) * 1099511628211ull;
            }
        }
        return p;
    };
    auto say = [](const char* what, Pass p) {
        double sum = 0;
        for (double x : p.runs) sum += x;
        std::sort(p.runs.begin(), p.runs.end());
        auto at = [&](double q) { return p.runs[static_cast<size_t>(q * (p.runs.size() - 1))]; };
        std::printf("%s a question: median %.0f us, 95%% %.0f us, worst %.0f us; a step %.1f us; a tell %.1f us\n", what,
                    at(.5), at(.95), p.runs.back(), sum / p.steps, p.tells / p.runs.size());
    };
    const Pass cold = pass();
    say("cold   ", cold);
    Pass warm = cold;
    for (int i = 1; i < passes; ++i) {           // the quietest pass: the machine does other work too
        Pass p = pass();
        double a = 0, b = 0;
        for (double x : p.runs) a += x;
        for (double x : warm.runs) b += x;
        if (a < b) warm = p;
    }
    say("warm   ", warm);
    std::printf("work    %zu cases, %zu questions, %ld steps, up to %zu atoms, states %016llx\n", cases.size(), cold.runs.size(),
                cold.steps, cold.atoms, static_cast<unsigned long long>(cold.states));
    std::printf("after   %ld KB, %zu events met\n", rss_kb() - m0, live.program().program.events.size());
}
