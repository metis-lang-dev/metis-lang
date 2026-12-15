// SPDX-License-Identifier: Apache-2.0
// Rules matched against the state (spec 21). The rule wire (metisc --rules)
// carries a program as it was written: its types, the rows of each guard
// predicate, one record per rule. Nothing is expanded ahead: the events that
// can fire in a state are found by joining the rules' atoms with the atoms
// the state holds, then with the guards' rows.
//
// An event met for the first time is appended to the program's event table
// and keeps its index, so everything that names events by index (firing,
// pricing, the projection) serves a rule program as it serves a ground one.
//
// What a rule can do is remembered, and looked for again only once an atom of
// one of its own predicates came or went (a count alone decides no match): a
// step changes a few atoms, so most of a program's rules stand as they were.
//
// The candidates come in the NORMATIVE order (refsample.canonical_events):
// bytewise by canonical line; events of one line by their rule's place, then
// by their bindings, each in its type's order.
#pragma once

#include <algorithm>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "metis/kernel.hpp"
#include "metis/program_key.hpp"
#include "metis/registry.hpp"

namespace metis {

using Const = uint32_t;

struct Term {
    bool var = false;
    uint32_t id = 0;                 // a variable's position, or a constant
};

struct Pattern {
    uint32_t pred = 0;
    std::vector<Term> args;
};

struct Rule {
    std::string name;
    int stage = 0, post = -1;        // post: a link's destination
    double weight = 1.0;
    std::vector<std::string> vars;
    std::vector<int> types;          // by variable
    std::vector<Pattern> consume, produce, persist, guards;
    std::vector<std::pair<Term, Term>> distinct;
    std::string factor;              // the weight port, "" when static
    bool complement = false;
    bool first = false;              // a link marked `@first`
    std::vector<Term> factor_args;
};

struct Type {
    std::string name;
    int parent = -1;                 // the type it is under
    bool open = false;               // members may arrive at run time
    bool base = false;               // only in a type under it: an interface it does not implement
    std::vector<Const> own;          // the constants declared in it
    Const any = 0;                   // `*name`: its run-time members in a guard's rows
    // with its subtypes' (Types::link):
    std::vector<Const> members;
    std::unordered_map<Const, int> rank;
    bool takes = false;              // open, or a subtype is
};

// the type tree, and the members that arrived at run time. Each of those
// has one type, the one it was declared with; a guard's rows know it by that
// type alone (`*name`)
struct Types {
    std::vector<Type> all;
    std::unordered_map<std::string, int> ids;
    std::unordered_map<Const, int> arrived;      // constant -> its type

    int id(const std::string& name) const {
        auto it = ids.find(name);
        if (it == ids.end()) throw std::invalid_argument("no type '" + name + "'");
        return it->second;
    }
    bool under(int a, int b) const {
        while (a >= 0 && a != b) a = all[a].parent;
        return a == b;
    }
    bool has(int type, Const c) const {
        if (all[type].rank.count(c)) return true;
        auto it = arrived.find(c);
        return it != arrived.end() && under(it->second, type);
    }
    // the place of a member among its type's: an arrived one after them all
    int rank(int type, Const c) const {
        auto it = all[type].rank.find(c);
        return it == all[type].rank.end() ? static_cast<int>(all[type].members.size()) : it->second;
    }
    // how a guard's rows name it, at a position of `type`
    Const row_name(int type, Const c) const {
        if (all[type].rank.count(c)) return c;
        auto it = arrived.find(c);
        return it == arrived.end() ? c : all[it->second].any;
    }
    // once every type is read: the members with the subtypes', a type's own first
    void link() {
        for (size_t t = 0; t < all.size(); ++t) {
            gather(static_cast<int>(t), all[t]);
            for (int a = static_cast<int>(t); all[t].open && a >= 0; a = all[a].parent)
                all[a].takes = true;
        }
    }

  private:
    void gather(int t, Type& into) const {
        for (Const c : all[t].own)
            if (into.rank.emplace(c, static_cast<int>(into.members.size())).second)
                into.members.push_back(c);
        for (size_t s = 0; s < all.size(); ++s)
            if (all[s].parent == t) gather(static_cast<int>(s), into);
    }
};

struct ConstsHash {
    size_t operator()(const std::vector<Const>& cs) const {
        uint64_t h = 1469598103934665603ull;
        for (Const c : cs) h = (h ^ c) * 1099511628211ull;
        return static_cast<size_t>(h ^ (h >> 32));
    }
};

// a guard predicate's rows, indexed by the positions a call has bound the
// first time it is called so
class GuardTable {
  public:
    std::vector<std::vector<Const>> rows;
    // a row's cells that name the member of an earlier one, (position, that one); in `rows` they read `*t` as it does
    std::unordered_map<int, std::vector<std::pair<int, int>>> same;

    // the rows that agree with `key` at the positions of `mask`; they stay
    // where they are while other calls index the table anew
    const std::vector<int>& find(uint32_t mask, const std::vector<Const>& key) {
        auto it = index_.find(mask);
        if (it == index_.end()) {
            it = index_.emplace(mask, Index{}).first;
            for (size_t r = 0; r < rows.size(); ++r) {
                std::vector<Const> k;
                for (size_t i = 0; i < rows[r].size(); ++i)
                    if (mask >> i & 1) k.push_back(rows[r][i]);
                it->second[k].push_back(static_cast<int>(r));
            }
        }
        static const std::vector<int> none;
        auto hit = it->second.find(key);
        return hit == it->second.end() ? none : hit->second;
    }

  private:
    using Index = std::unordered_map<std::vector<Const>, std::vector<int>, ConstsHash>;
    std::map<uint32_t, Index> index_;
};

// what a member of `type` brings when it arrives: `pred(before, it, after)`
struct Brought {
    std::string before, after;
    int type = 0, n = 0;
    std::string atom(const std::string& member) const { return before + member + after; }
};

struct RuleSet {
    Interner consts, preds;
    Types types;
    std::unordered_map<Const, int> any;                        // `*name` -> its type
    std::unordered_map<uint32_t, std::vector<int>> signatures; // pred -> its argument types
    std::unordered_map<uint32_t, GuardTable> tables;
    std::vector<Rule> rules;
    std::vector<Brought> brought;
    std::vector<std::string> parents;                          // by type, as read

    void link() {                    // a parent may be declared after its subtype
        for (size_t t = 0; t < parents.size(); ++t)
            if (parents[t] != "-") types.all[t].parent = types.id(parents[t]);
        types.link();
    }
};

inline std::set<std::string> factors_of(const RuleSet& rs) {
    std::set<std::string> out;
    for (const Rule& r : rs.rules)
        if (!r.factor.empty()) out.insert(r.factor);
    return out;
}

// one record of the rule wire into `rs`; false: not one of its records
inline bool read_rule_record(const std::string& tag, std::istringstream& ls, RuleSet& rs,
                             uint32_t& table) {
    std::string tok;
    if (tag == "T") {
        Type t;
        std::string parent, kind;
        ls >> t.name >> parent >> kind;
        t.base = kind == "base";
        t.open = kind == "open" || t.base;
        while (ls >> tok) t.own.push_back(rs.consts.get(tok));
        const int id = static_cast<int>(rs.types.all.size());
        t.any = rs.consts.get("*" + t.name);
        rs.any[t.any] = id;
        rs.types.ids[t.name] = id;
        rs.types.all.push_back(std::move(t));
        rs.parents.push_back(parent);
    } else if (tag == "P") {
        ls >> tok;
        auto& sig = rs.signatures[rs.preds.get(tok)];
        while (ls >> tok) sig.push_back(rs.types.id(tok));
    } else if (tag == "H") {
        ls >> tok;
        table = rs.preds.get(tok);
        rs.tables[table];
    } else if (tag == "h") {
        std::vector<Const> row;
        GuardTable& t = rs.tables.at(table);
        while (ls >> tok) {
            if (tok[0] != '=') { row.push_back(rs.consts.get(tok)); continue; }
            const int of = std::stoi(tok.substr(1)) - 1;
            t.same[static_cast<int>(t.rows.size())].emplace_back(static_cast<int>(row.size()), of);
            row.push_back(row.at(of));
        }
        t.rows.push_back(std::move(row));
    } else if (tag == "A") {            // an atom with its one variable
        Brought b;
        ls >> tok >> b.n;
        const size_t open = tok.find('(');
        const auto& sig = rs.signatures.at(rs.preds.get(tok.substr(0, open)));
        size_t at = open + 1, arg = 0;
        while (!(tok.at(at) >= 'A' && tok[at] <= 'Z')) at = tok.find(',', at) + 1, ++arg;
        b.before = tok.substr(0, at);
        b.after = tok.substr(tok.find_first_of(",)", at));
        b.type = sig.at(arg);
        rs.brought.push_back(std::move(b));
    } else if (tag == "R" || tag == "F") {   // F: a link marked `@first`
        Rule r;
        r.first = tag == "F";
        ls >> r.stage >> r.post >> r.weight >> r.name;
        std::unordered_map<std::string, uint32_t> vars;
        auto term = [&](const std::string& s) {
            auto it = vars.find(s);
            return it != vars.end() ? Term{true, it->second} : Term{false, rs.consts.get(s)};
        };
        auto pattern = [&](const std::string& s) {
            Pattern p;
            const size_t b = s.find('(');
            p.pred = rs.preds.get(s.substr(0, b));
            if (b == std::string::npos) return p;
            std::istringstream as(s.substr(b + 1, s.size() - b - 2));
            for (std::string a; std::getline(as, a, ',');) p.args.push_back(term(a));
            return p;
        };
        std::string sec;
        while (ls >> tok) {
            if (tok == ";") {
                ls >> sec;
                if (sec == "w") {
                    int c = 0;
                    ls >> r.factor >> c;
                    r.complement = c != 0;
                }
                continue;
            }
            if (sec == "v") {
                vars[tok] = static_cast<uint32_t>(r.vars.size());
                r.vars.push_back(tok);
                ls >> tok;
                r.types.push_back(rs.types.id(tok));
            } else if (sec == "d") {
                const Term a = term(tok);
                ls >> tok;
                r.distinct.emplace_back(a, term(tok));
            } else if (sec == "w") {
                r.factor_args.push_back(term(tok));
            } else if (sec == "c") r.consume.push_back(pattern(tok));
            else if (sec == "o") r.produce.push_back(pattern(tok));
            else if (sec == "p") r.persist.push_back(pattern(tok));
            else if (sec == "g") r.guards.push_back(pattern(tok));
            else throw std::runtime_error("rule " + r.name + ": no section '" + sec + "'");
        }
        rs.rules.push_back(std::move(r));
    } else {
        return false;
    }
    return true;
}

class Matcher {
  public:
    // the tables it appends to are the loaded program's: they outlive it
    Matcher(RuleSet rs, Program& program, std::vector<WeightRef>& refs, Interner& atoms)
        : rs_(std::move(rs)), program_(program), refs_(refs), atoms_(atoms),
          by_tier_(program.stage_names.size() * kTiers) {
        for (size_t i = 0; i < rs_.rules.size(); ++i) {
            const Rule& r = rs_.rules[i];
            by_tier_.at(r.stage * kTiers + tier_of(r.post, r.first)).push_back(static_cast<int>(i));
        }
        found_.resize(rs_.rules.size());
        held_.resize(rs_.preds.names.size());
        readers_.resize(rs_.preds.names.size());
        for (size_t i = 0; i < rs_.rules.size(); ++i)
            for (const auto* side : {&rs_.rules[i].consume, &rs_.rules[i].persist})
                for (const Pattern& p : *side)
                    if (std::find(readers_[p.pred].begin(), readers_[p.pred].end(), static_cast<int>(i)) ==
                        readers_[p.pred].end())
                        readers_[p.pred].push_back(static_cast<int>(i));
    }

    const RuleSet& rules() const { return rs_; }
    int rule_of(int event) const { return order_.at(event).rule; }

    // a member arrives in an open type: true. Declared again alike, nothing
    // changes: false
    bool arrive(const std::string& type, const std::string& name) {
        Types& ts = rs_.types;
        const int t = ts.id(type);
        if (!ts.all[t].open) throw std::invalid_argument("type '" + type + "' is closed");
        if (ts.all[t].base)
            throw std::invalid_argument("'" + type + "' is an interface's type: '" + name +
                                        "' must come in a type under it");
        if (name.empty() || name.find_first_of(" (),;=[]*$\t\n") != std::string::npos)
            throw std::invalid_argument("'" + name + "' is no constant");
        const Const c = rs_.consts.get(name);
        for (const Type& k : ts.all)
            if (k.takes && k.rank.count(c))
                throw std::invalid_argument("'" + name + "' is declared in the program");
        auto [it, fresh] = ts.arrived.emplace(c, t);
        if (!fresh && it->second != t)
            throw std::invalid_argument("'" + name + "' is a " + ts.all[it->second].name + " already");
        if (fresh) members_at_ = ++clock_;
        return fresh;
    }
    // what it brings with it, by atom
    std::map<Atom, int> brings(const std::string& name) {
        std::map<Atom, int> out;
        const int t = rs_.types.arrived.at(rs_.consts.get(name));
        for (const Brought& b : rs_.brought)
            if (rs_.types.under(t, b.type)) out[atoms_.get(b.atom(name))] = b.n;
        return out;
    }
    // and leaves; its atoms must have left before (Live::leave)
    void leave(const std::string& name) {
        rs_.types.arrived.erase(rs_.consts.get(name));
        members_at_ = ++clock_;
    }

    // the arrived members, (type, name), sorted
    std::vector<std::pair<std::string, std::string>> arrived() const {
        std::vector<std::pair<std::string, std::string>> out;
        for (const auto& [c, t] : rs_.types.arrived)
            out.emplace_back(rs_.types.all[t].name, rs_.consts.names[c]);
        std::sort(out.begin(), out.end());
        return out;
    }

    // why the state may not hold `atom`, "" when it may: only an argument
    // whose type takes run-time members is judged, as no other can be new
    std::string refuse(Atom atom) {
        const Parsed p = parsed(atom);
        auto it = rs_.signatures.find(p.pred);
        if (it == rs_.signatures.end() || it->second.size() != p.args.size()) return "";
        for (size_t i = 0; i < p.args.size(); ++i) {
            const int t = it->second[i];
            if (rs_.types.all[t].takes && !rs_.types.has(t, p.args[i]))
                return atoms_.names[atom] + ": '" + rs_.consts.names[p.args[i]] + "' is no " +
                       rs_.types.all[t].name + " (declare it: member " + rs_.types.all[t].name +
                       " " + rs_.consts.names[p.args[i]] + ")";
        }
        return "";
    }
    bool names(Atom atom, const std::string& constant) {
        const Const c = rs_.consts.get(constant);
        const Parsed& p = parsed(atom);
        return std::find(p.args.begin(), p.args.end(), c) != p.args.end();
    }

    // the events of (stage, tier) whose atoms `counts` all holds, in the
    // normative order
    void candidates(int stage, int tier, const Counts& counts, std::vector<int>& out) {
        hold(counts);
        out.clear();
        for (int i : by_tier_[stage * kTiers + tier]) {
            const std::vector<int>& f = matches(i);
            out.insert(out.end(), f.begin(), f.end());
        }
        place_new();
        std::sort(out.begin(), out.end(), [this](int x, int y) { return rank_[x] < rank_[y]; });
    }

    // the names of a rule's events that agree with `given` (variable ->
    // constant), whatever the state holds: its guards, types and `<>` alone
    // decide. At most `limit` (0: all); none of them enters the event table
    std::vector<std::string> instances(int rule, const std::map<std::string, std::string>& given,
                                       size_t limit) {
        const Rule& r = rs_.rules.at(rule);
        bind_.assign(r.vars.size(), kFree);
        for (const auto& [var, name] : given) {
            const auto v = std::find(r.vars.begin(), r.vars.end(), var);
            if (v == r.vars.end())
                throw std::invalid_argument(r.name + " has no variable " + var);
            const Const c = rs_.consts.get(name);
            const size_t at = v - r.vars.begin();
            if (!rs_.types.has(r.types[at], c)) return {};
            bind_[at] = c;
        }
        Asked asked{{}, limit};
        asked_ = &asked;
        std::vector<int> none;
        all_guards(rule, none);
        asked_ = nullptr;
        return {asked.names.begin(), asked.names.end()};
    }

    // a pattern of a rule as the program writes it: "in_room(X,R)"
    std::string text(const Rule& r, const Pattern& p) const {
        std::string s = rs_.preds.names[p.pred];
        for (size_t i = 0; i < p.args.size(); ++i)
            s += (i ? "," : "(") +
                 (p.args[i].var ? r.vars[p.args[i].id] : rs_.consts.names[p.args[i].id]);
        return p.args.empty() ? s : s + ")";
    }

  private:
    static constexpr Const kFree = UINT32_MAX;
    struct Asked {                   // an `instances` in progress
        std::set<std::string> names;
        size_t limit;
        bool full() const { return limit && names.size() >= limit; }
    };

    struct Parsed {
        uint32_t pred;
        std::vector<Const> args;
    };
    struct Order {                   // the normative order of one event
        std::string line;
        int rule;
        std::vector<int> ranks;
        std::vector<std::string> arrived;   // its run-time members, bytewise
        bool operator<(const Order& o) const {
            if (const int c = line.compare(o.line)) return c < 0;
            if (rule != o.rule) return rule < o.rule;
            return ranks != o.ranks ? ranks < o.ranks : arrived < o.arrived;
        }
    };

    // an atom's predicate and constants, read from its name once
    const Parsed& parsed(Atom a) {
        while (parsed_.size() <= a) {
            const std::string& s = atoms_.names[parsed_.size()];
            const size_t b = s.find('(');
            Parsed p{rs_.preds.get(s.substr(0, b)), {}};
            if (b != std::string::npos) {
                std::istringstream as(s.substr(b + 1, s.size() - b - 2));
                for (std::string c; std::getline(as, c, ',');)
                    p.args.push_back(rs_.consts.get(c));
            }
            parsed_.push_back(std::move(p));
        }
        return parsed_[a];
    }

    // what the last state held, and when an atom of a predicate last came or went
    struct Held {
        std::vector<Atom> atoms;
        uint64_t at = 0;
    };
    // a predicate's atoms changed: what the rules that read it found is to be looked for again
    void moved(uint32_t pred) {
        if (pred < readers_.size())
            for (int rule : readers_[pred]) found_[rule].stale = true;
    }
    // a predicate's atoms by the constant at each argument, once it holds many: a join looks only at those that agree
    // with what is bound (a few are quicker to scan than to index). Beside Held, which every step reads for every rule.
    using ByArg = std::vector<std::unordered_map<Const, std::vector<Atom>>>;
    static constexpr size_t kIndexFrom = 32;
    void held_add(uint32_t pred, Held& h, Atom a, const std::vector<Const>& args) {
        h.atoms.push_back(a);
        if (pred >= index_.size()) index_.resize(pred + 1);
        std::unique_ptr<ByArg>& ix = index_[pred];
        if (ix) {
            for (size_t i = 0; i < args.size(); ++i) (*ix)[i][args[i]].push_back(a);
        } else if (h.atoms.size() >= kIndexFrom) {
            ix = std::make_unique<ByArg>(args.size());
            for (Atom b : h.atoms)
                for (size_t i = 0; i < parsed_[b].args.size(); ++i) (*ix)[i][parsed_[b].args[i]].push_back(b);
        }
    }
    void held_drop(uint32_t pred, Held& h, Atom a, const std::vector<Const>& args) {
        h.atoms.erase(std::find(h.atoms.begin(), h.atoms.end(), a));
        if (pred >= index_.size() || !index_[pred]) return;
        ByArg& ix = *index_[pred];
        for (size_t i = 0; i < args.size(); ++i) {
            auto it = ix[i].find(args[i]);
            it->second.erase(std::find(it->second.begin(), it->second.end(), a));
            if (it->second.empty()) ix[i].erase(it);
        }
    }
    Held& held(uint32_t pred) {
        if (pred >= held_.size()) held_.resize(pred + 1);
        return held_[pred];
    }

    // the state now: `counts` is sorted by atom, as the last one was
    void hold(const Counts& counts) {
        const uint64_t now = clock_ + 1;
        next_.clear();
        size_t k = 0;
        auto gone = [&](Atom a) {
            const auto& pa = parsed(a);
            held_drop(pa.pred, held(pa.pred), a, pa.args);
            Held& h = held(pa.pred);
            if (h.at != now) moved(pa.pred);
            h.at = clock_ = now;
        };
        for (const auto& [a, n] : counts) {
            if (n <= 0) continue;
            while (k < present_.size() && present_[k] < a) gone(present_[k++]);
            if (k < present_.size() && present_[k] == a) ++k;
            else {
                const auto& pa = parsed(a);
                Held& h = held(pa.pred);
                held_add(pa.pred, h, a, pa.args);
                if (h.at != now) moved(pa.pred);
                h.at = clock_ = now;
            }
            next_.push_back(a);
        }
        while (k < present_.size()) gone(present_[k++]);
        present_.swap(next_);
    }

    // the events of a rule in the state held, each once
    struct Found {
        std::vector<int> events;
        uint64_t at = 0;             // 0: never looked for
        bool stale = false;          // a predicate it reads has changed since
    };
    const std::vector<int>& matches(int rule) {
        Found& f = found_[rule];
        if (f.at > 0 && f.at >= members_at_ && !f.stale) return f.events;
        f.stale = false;
        f.events.clear();
        match(rule, f.events);
        std::sort(f.events.begin(), f.events.end());
        f.events.erase(std::unique(f.events.begin(), f.events.end()), f.events.end());
        f.at = clock_;
        return f.events;
    }

    void match(int rule, std::vector<int>& out) {
        const Rule& r = rs_.rules[rule];
        todo_.clear();
        for (const auto* side : {&r.consume, &r.persist})
            for (const Pattern& p : *side) {
                if (held(p.pred).atoms.empty()) return;
                todo_.push_back(&p);
            }
        // the predicate with the fewest atoms first
        std::stable_sort(todo_.begin(), todo_.end(), [this](const Pattern* a, const Pattern* b) {
            return held_[a->pred].atoms.size() < held_[b->pred].atoms.size();
        });
        bind_.assign(r.vars.size(), kFree);
        trail_.clear();
        join_atoms(rule, 0, out);
    }

    // bind a pattern's terms to constants; what it bound is on the trail
    bool unify(const Rule& r, const std::vector<Term>& args, const std::vector<Const>& cs) {
        if (args.size() != cs.size()) return false;
        for (size_t i = 0; i < args.size(); ++i) {
            const Term& t = args[i];
            if (!t.var) {
                if (t.id != cs[i]) return false;
            } else if (bind_[t.id] != kFree) {
                if (bind_[t.id] != cs[i]) return false;
            } else {
                if (!rs_.types.has(r.types[t.id], cs[i])) return false;
                bind_[t.id] = cs[i];
                trail_.push_back(t.id);
            }
        }
        return true;
    }
    void undo(size_t to) {
        for (; trail_.size() > to; trail_.pop_back()) bind_[trail_.back()] = kFree;
    }

    void join_atoms(int rule, size_t at, std::vector<int>& out) {
        if (at == todo_.size()) return all_guards(rule, out);
        const Rule& r = rs_.rules[rule];
        const size_t mark = trail_.size();
        const uint32_t pred = todo_[at]->pred;
        if (pred < index_.size() && index_[pred]) return join_indexed(rule, at, out, agreeing(pred, todo_[at]->args));
        for (Atom a : held_[pred].atoms) {
            if (unify(r, todo_[at]->args, parsed_[a].args)) join_atoms(rule, at + 1, out);
            undo(mark);
        }
    }
    __attribute__((noinline)) void join_indexed(int rule, size_t at, std::vector<int>& out, const std::vector<Atom>& those) {
        const Rule& r = rs_.rules[rule];
        const size_t mark = trail_.size();
        for (Atom a : those) {
            if (unify(r, todo_[at]->args, parsed_[a].args)) join_atoms(rule, at + 1, out);
            undo(mark);
        }
    }
    // of an indexed predicate's atoms, the fewest that agree with a constant or a bound variable of the pattern
    const std::vector<Atom>& agreeing(uint32_t pred, const std::vector<Term>& args) const {
        static const std::vector<Atom> none;
        const std::vector<Atom>* those = &held_[pred].atoms;
        const ByArg& ix = *index_[pred];
        for (size_t i = 0; i < args.size(); ++i) {
            const Const c = value(args[i]);
            if (c == kFree) continue;
            auto it = ix[i].find(c);
            if (it == ix[i].end()) return none;
            if (it->second.size() < those->size()) those = &it->second;
        }
        return *those;
    }

    // a row's cells against a guard's: a cell `*t` is every run-time member
    // of t, the bound one or each in turn; a cell of `same` is the one its earlier cell took
    void join_row(int rule, const Pattern& g, const std::vector<Const>& row, size_t at, size_t next,
                  std::vector<int>& out, const std::vector<std::pair<int, int>>* same) {
        const Rule& r = rs_.rules[rule];
        if (at == row.size()) return join_guards(rule, next, out);
        const Term& t = g.args[at];
        if (!t.var) {                // by the index already
            return join_row(rule, g, row, at + 1, next, out, same);
        }
        if (same)
            for (const auto& [here, of] : *same)
                if (here == static_cast<int>(at)) return join_same(rule, g, row, at, next, out, same, value(g.args[of]));
        Const& b = bind_[t.id];
        const int type = r.types[t.id];
        if (b != kFree) {            // bound before the guard, or by an earlier cell of it
            if (rs_.types.row_name(type, b) == row[at])
                join_row(rule, g, row, at + 1, next, out, same);
            return;
        }
        auto any = rs_.any.find(row[at]);
        if (any == rs_.any.end()) {
            if (!rs_.types.has(type, row[at])) return;
            b = row[at];
            join_row(rule, g, row, at + 1, next, out, same);
        } else {
            for (Const c : arrived_in(any->second))
                if (rs_.types.arrived.at(c) == any->second && rs_.types.has(type, c)) {
                    bind_[t.id] = c;
                    join_row(rule, g, row, at + 1, next, out, same);
                }
        }
        bind_[t.id] = kFree;
    }
    void join_same(int rule, const Pattern& g, const std::vector<Const>& row, size_t at, size_t next,
                   std::vector<int>& out, const std::vector<std::pair<int, int>>* same, Const c) {
        const uint32_t v = g.args[at].id;
        const Const was = bind_[v];
        if (was == kFree ? !rs_.types.has(rs_.rules[rule].types[v], c) : was != c) return;
        bind_[v] = c;
        join_row(rule, g, row, at + 1, next, out, same);
        bind_[v] = was;
    }

    // the run-time members of a type and of those under it
    std::vector<Const> arrived_in(int type) const {
        std::vector<Const> out;
        for (const auto& [c, t] : rs_.types.arrived)
            if (rs_.types.under(t, type)) out.push_back(c);
        return out;
    }

    void all_guards(int rule, std::vector<int>& out) {
        guards_.clear();
        for (const Pattern& g : rs_.rules[rule].guards) guards_.push_back(&g);
        join_guards(rule, 0, out);
    }
    // guards_ from `at` on are still to join: the one with the fewest open
    // variables next. The list is as it was when the call returns
    void join_guards(int rule, size_t at, std::vector<int>& out) {
        if (at == guards_.size()) return join_types(rule, 0, out);
        size_t next = at;
        long fewest = -1;
        for (size_t k = at; k < guards_.size(); ++k) {
            long open = 0;
            for (const Term& t : guards_[k]->args) open += t.var && bind_[t.id] == kFree;
            if (fewest < 0 || open < fewest) fewest = open, next = k;
        }
        std::swap(guards_[at], guards_[next]);
        const Rule& r = rs_.rules[rule];
        const Pattern* g = guards_[at];
        uint32_t mask = 0;
        key_.clear();
        for (size_t i = 0; i < g->args.size(); ++i) {
            const Term& t = g->args[i];
            const Const c = t.var ? bind_[t.id] : t.id;
            if (c == kFree) continue;
            mask |= 1u << i;
            key_.push_back(t.var ? rs_.types.row_name(r.types[t.id], c) : c);
        }
        GuardTable& table = rs_.tables.at(g->pred);
        for (int row : table.find(mask, key_)) {
            const auto same = table.same.find(row);
            join_row(rule, *g, table.rows[row], 0, at + 1, out, same == table.same.end() ? nullptr : &same->second);
        }
        std::swap(guards_[at], guards_[next]);
    }

    // a variable no atom and no guard bound ranges over its type
    void join_types(int rule, size_t v, std::vector<int>& out) {
        const Rule& r = rs_.rules[rule];
        if (asked_ && asked_->full()) return;
        while (v < r.vars.size() && bind_[v] != kFree) ++v;
        if (v == r.vars.size()) {
            for (const auto& [x, y] : r.distinct)
                if (value(x) == value(y)) return;
            if (asked_) {
                asked_->names.insert(event_name(r));
                return;
            }
            out.push_back(event(rule));
            return;
        }
        for (Const c : rs_.types.all[r.types[v]].members) {
            bind_[v] = c;
            join_types(rule, v + 1, out);
        }
        if (rs_.types.all[r.types[v]].takes)
            for (Const c : arrived_in(r.types[v])) {
                bind_[v] = c;
                join_types(rule, v + 1, out);
            }
        bind_[v] = kFree;
    }

    // the events met since the last call take their places in the normative
    // order: an event's rank is its place among all met so far
    void place_new() {
        const size_t old = placed_.size();
        if (old == order_.size()) return;
        auto before = [this](int x, int y) { return order_[x] < order_[y]; };
        for (size_t i = old; i < order_.size(); ++i) placed_.push_back(static_cast<int>(i));
        std::sort(placed_.begin() + old, placed_.end(), before);
        std::inplace_merge(placed_.begin(), placed_.begin() + old, placed_.end(), before);
        rank_.resize(order_.size());
        for (size_t k = 0; k < placed_.size(); ++k) rank_[placed_[k]] = static_cast<int>(k);
    }

    Const value(const Term& t) const { return t.var ? bind_[t.id] : t.id; }

    std::string event_name(const Rule& r) const {
        std::string s = r.name;
        for (size_t v = 0; v < r.vars.size(); ++v)
            s += (v ? "," : "[") + r.vars[v] + "=" + rs_.consts.names[bind_[v]];
        return r.vars.empty() ? s : s + "]";
    }

    // the event of `rule` under the present bindings: the one it had, or new
    int event(int rule) {
        std::vector<Const> key(bind_);
        key.push_back(static_cast<Const>(rule));
        auto it = events_.find(key);
        if (it != events_.end()) return it->second;
        const Rule& r = rs_.rules[rule];
        Event e;
        e.name = event_name(r);
        Order o;
        o.rule = rule;
        for (size_t v = 0; v < r.vars.size(); ++v) {
            o.ranks.push_back(rs_.types.rank(r.types[v], bind_[v]));
            if (!rs_.types.all[r.types[v]].rank.count(bind_[v]))
                o.arrived.push_back(rs_.consts.names[bind_[v]]);
        }
        e.stage = r.stage;
        e.post = r.post;
        e.first = r.first;
        e.weight = r.weight;
        e.consume = atoms_of(r.consume);
        e.produce = atoms_of(r.produce);
        e.persist = atoms_of(r.persist);
        o.line = canonical::body_of(e, atoms_);
        if (r.post >= 0)
            o.line = (r.first ? "f " : "l ") + program_.stage_names[r.stage] + " " + program_.stage_names[r.post] + " ; " + o.line;
        WeightRef ref;
        ref.factor = r.factor;
        ref.complement = r.complement;
        for (const Term& t : r.factor_args) ref.args.push_back(rs_.consts.names[value(t)]);
        const int i = static_cast<int>(program_.events.size());
        program_.events.push_back(std::move(e));
        refs_.push_back(std::move(ref));
        order_.push_back(std::move(o));
        events_.emplace(std::move(key), i);
        return i;
    }

    // the multiset, in the ground wire's order: by atom name
    Counts atoms_of(const std::vector<Pattern>& ps) {
        std::map<std::string, int> m;
        for (const Pattern& p : ps) {
            std::string s = rs_.preds.names[p.pred];
            for (size_t i = 0; i < p.args.size(); ++i)
                s += (i ? "," : "(") + rs_.consts.names[value(p.args[i])];
            if (!p.args.empty()) s += ")";
            ++m[s];
        }
        Counts out;
        for (const auto& [s, n] : m) out.emplace_back(atoms_.get(s), n);
        return out;
    }

    RuleSet rs_;
    Program& program_;
    std::vector<WeightRef>& refs_;
    Interner& atoms_;
    std::vector<std::vector<int>> by_tier_;                  // stage * kTiers + tier -> rules
    std::vector<Parsed> parsed_;                             // by atom id
    uint64_t clock_ = 1;                                     // moves when the state or the members do
    uint64_t members_at_ = 0;                                // the members' last change
    std::vector<Atom> present_, next_;                       // the state held, sorted
    std::vector<Held> held_;                                 // ... by predicate
    std::vector<std::unique_ptr<ByArg>> index_;              // ... and by argument, where many
    std::vector<Found> found_;                               // by rule
    std::vector<std::vector<int>> readers_;                  // by predicate: the rules that consume or read it
    std::vector<Const> bind_, key_;                          // the join's bindings, a guard's key
    std::vector<uint32_t> trail_;                            // the variables bound, in order
    std::vector<const Pattern*> todo_, guards_;              // the atoms, the guards to join
    Asked* asked_ = nullptr;
    std::unordered_map<std::vector<Const>, int, ConstsHash> events_;   // (bindings, rule) -> event
    std::vector<Order> order_;                               // by event
    std::vector<int> placed_, rank_;                         // the events in order; by event, its place
};

}  // namespace metis
