// SPDX-License-Identifier: Apache-2.0
// metispy's program_key (kernel/canonical.py canonical_bytes): the SHA-256 of
//   "metis-canonical 1", per stage in order "stage <name>" and its clause
//   lines sorted bytewise, then the link lines sorted, then
//   "init-stage <name>" and the init lines "i atom:n" (n > 0) sorted.
// A clause line is "c <consume> ; <produce> ; <persist> ; w <weight %.17g>",
// a link's "l <from> <to> ; " and the same; a multiset is its "atom:n"
// items (n > 0) sorted bytewise and joined by ",", "-" when empty.
//
// The body (everything before the init stage) is the program's alone: it is
// hashed once and its state kept (BodyDigest, about a hundred bytes), so a
// key at any (stage, counts) hashes only its tail. The body itself — tens of
// MB in a large composition — is never kept, and is built one stage's lines
// at a time.
#pragma once

#include <algorithm>
#include <cstdio>
#include <map>
#include <string>
#include <utility>
#include <vector>

#include "metis/kernel.hpp"
#include "metis/sha256.hpp"

namespace metis {

namespace canonical {

inline void mset(std::string& out, const Counts& cs, const Interner& atoms) {
    std::vector<std::string> items;
    items.reserve(cs.size());
    for (const auto& [a, n] : cs)
        if (n > 0) items.push_back(atoms.names[a] + ":" + std::to_string(n));
    if (items.empty()) {
        out += '-';
        return;
    }
    std::sort(items.begin(), items.end());
    for (size_t i = 0; i < items.size(); ++i) {
        if (i) out += ',';
        out += items[i];
    }
}

// "%.17g", as Go's strconv.FormatFloat(w, 'g', 17, 64) and python's
// repr-free "%.17g" write it
inline std::string weight(double w) {
    char buf[40];
    std::snprintf(buf, sizeof buf, "%.17g", w);
    return buf;
}

inline std::string body_of(const Event& e, const Interner& atoms) {
    std::string s;
    mset(s, e.consume, atoms);
    s += " ; ";
    mset(s, e.produce, atoms);
    s += " ; ";
    mset(s, e.persist, atoms);
    s += " ; w ";
    s += weight(e.weight);
    return s;
}

inline void line(Sha256& h, const std::string& s) {
    h.update(s);
    h.update("\n", 1);
}

}  // namespace canonical

// the hashed body of a program whose stages carry their names
inline Sha256 body_digest(const Program& p, const Interner& atoms) {
    Sha256 h;
    canonical::line(h, "metis-canonical 1");
    const int ns = static_cast<int>(p.stage_names.size());
    std::vector<std::string> lines;
    for (int s = 0; s < ns; ++s) {
        canonical::line(h, "stage " + p.stage_names[s]);
        lines.clear();
        for (const Event& e : p.events)
            if (e.post < 0 && e.stage == s) lines.push_back("c " + canonical::body_of(e, atoms));
        std::sort(lines.begin(), lines.end());
        for (const auto& l : lines) canonical::line(h, l);
    }
    lines.clear();
    for (const Event& e : p.events)
        if (e.post >= 0)
            lines.push_back((e.first ? "f " : "l ") + p.stage_names.at(e.stage) + " " + p.stage_names.at(e.post) +
                            " ; " + canonical::body_of(e, atoms));
    std::sort(lines.begin(), lines.end());
    for (const auto& l : lines) canonical::line(h, l);
    return h;
}

// A rule program's body (spec 21) is its wire but for the I and S records,
// from N on: the loader hashes it as it reads. Such a key never equals a ground one, and
// the members that have arrived are part of the state, so of the tail.

// program_key at (stage, counts): the body's digest resumed with the tail
inline std::string program_key(const Sha256& body, const std::string& stage,
                               const std::map<std::string, int>& counts,
                               const std::vector<std::pair<std::string, std::string>>& members = {}) {
    Sha256 h = body;
    for (const auto& [type, name] : members) canonical::line(h, "member " + type + " " + name);
    canonical::line(h, "init-stage " + stage);
    std::vector<std::string> lines;
    for (const auto& [a, n] : counts)
        if (n > 0) lines.push_back("i " + a + ":" + std::to_string(n));
    std::sort(lines.begin(), lines.end());
    for (const auto& l : lines) canonical::line(h, l);
    return h.hex();
}

}  // namespace metis
