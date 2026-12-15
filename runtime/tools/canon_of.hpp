// SPDX-License-Identifier: Apache-2.0
// The normative order of a ground wire's events, as its sidecar's canon gives it.
#pragma once
#include <algorithm>
#include <numeric>
#include <string>
#include <vector>

#include "metis/live.hpp"

namespace metis {
inline std::vector<int> canon_of(const LoadedProgram& lp) {
    const auto& ev = lp.program.events;
    std::vector<std::string> line;
    for (const Event& e : ev)
        line.push_back((e.post >= 0 ? (e.first ? "f " : "l ") + lp.program.stage_names[e.stage] + " " +
                                          lp.program.stage_names[e.post] + " ; "
                                    : "") + canonical::body_of(e, lp.atoms));
    std::vector<int> by(ev.size());
    std::iota(by.begin(), by.end(), 0);
    std::stable_sort(by.begin(), by.end(), [&](int a, int b) {
        const bool la = ev[a].post >= 0, lb = ev[b].post >= 0;
        if (la != lb) return lb;
        if (!la && ev[a].stage != ev[b].stage) return ev[a].stage < ev[b].stage;
        return line[a] < line[b];
    });
    std::vector<int> canon(ev.size());
    for (size_t k = 0; k < by.size(); ++k) canon[by[k]] = static_cast<int>(k);
    return canon;
}
}  // namespace metis
