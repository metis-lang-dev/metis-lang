(* SPDX-License-Identifier: Apache-2.0 *)
type loc = { file : string; line : int; col : int; decl : string }

type src = {
  s_loc : loc; s_subject : string list; s_context : string list;
  s_layers : string }

type t = {
  code : string; severity : string; loc : loc;
  subject : string list; context : string list;
  data : (string * string) list; hint : string; text : string }

exception Defect of string

let context_cap = 32   (* a long rule's closure: the corpus's largest is 23 (ALFWorld's take_open) *)

(* BEGIN GENERATED from metispy metis/kernel/diagnostics.py by
   metispy/tools/gen_metisc_registry.py — never hand-edit *)
let registry = [
  ("doc-missing", ("error", "compile"));
  ("fact-var-conflict", ("error", "compile"));
  ("var-type-conflict", ("error", "compile"));
  ("var-untypable", ("error", "compile"));
  ("rhs-var-unbound", ("error", "compile"));
  ("arity-mismatch", ("error", "compile"));
  ("fact-not-bwd", ("error", "compile"));
  ("link-post-bwd", ("error", "compile"));
  ("const-not-in-type", ("error", "compile"));
  ("fact-var-singleton", ("warning", "compile"));
  ("weight-port-undeclared", ("error", "compile"));
  ("weight-arg-not-var", ("error", "compile"));
  ("reads-formal-not-var", ("error", "compile"));
  ("reads-persist-marker", ("error", "compile"));
  ("reads-not-resource", ("error", "compile"));
  ("reads-guard-not-bwd", ("error", "compile"));
  ("reads-var-unbound", ("error", "compile"));
  ("include-cycle", ("error", "compile"));
  ("hiding-unknown", ("error", "compile"));
  ("hiding-shadow", ("error", "compile"));
  ("rule-duplicate", ("error", "compile"));
  ("extends-no-base", ("error", "compile"));
  ("decl-duplicate", ("error", "compile"));
  ("mark-name-unknown", ("error", "compile"));
  ("family-member-unknown", ("error", "compile"));
  ("family-member-signature", ("error", "compile"));
  ("family-produced", ("error", "compile"));
  ("negation-not-pair", ("error", "compile"));
  ("family-unread", ("warning", "compile"));
  ("invariant-member-unknown", ("error", "compile"));
  ("invariant-member-signature", ("error", "compile"));
  ("invariant-broken", ("error", "compile"));
  ("type-unknown", ("error", "compile"));
  ("type-abstract", ("warning", "compile"));
  ("type-parent", ("error", "compile"));
  ("interface-member", ("error", "compile"));
  ("guard-cyclic", ("warning", "compile"));
  ("containment-produce", ("error", "kernel"));
  ("containment-consume", ("error", "kernel"));
  ("pred-undeclared", ("error", "kernel"));
  ("bwd-as-resource", ("error", "kernel"));
  ("layer-unknown", ("error", "kernel"));
  ("stage-unknown", ("error", "kernel"));
  ("link-stage-unknown", ("error", "kernel"));
  ("horn-head-not-bwd", ("error", "kernel"));
  ("horn-body-not-bwd", ("error", "kernel"));
  ("pred-namespace-unknown", ("error", "kernel"));
  ("pred-resource-and-bwd", ("error", "kernel"));
  ("namespace-layer-unknown", ("error", "kernel"));
  ("pack-redeclares", ("error", "admission"));
  ("pack-claims-base-namespace", ("error", "admission"));
  ("pack-adds-stage", ("error", "admission"));
  ("pack-extends-closed", ("error", "admission"));
  ("type-incomplete", ("error", "ground"));
  ("interface-incomplete", ("error", "ground"));
  ("interface-many", ("error", "ground"));
  ("provenance-shape", ("warning", "loop"));
  ("type-open", ("error", "runtime"));
  ("reads-undeclared", ("error", "runtime"));
  ("state-budget", ("note", "runtime"));
  ("horn-nonground", ("error", "runtime"));
  ("exact-unreachable", ("note", "runtime"));
  ("invariant-init", ("error", "runtime"));
  ("state-dead-end", ("warning", "lint"));
  ("state-unproduced", ("warning", "lint"));
  ("rules-twin-body", ("warning", "lint"));
  ("report-ungated", ("warning", "lint"));
  ("stages-twice", ("warning", "lint"));
  ("belief-in-safety", ("warning", "lint"));
  ("enter-equals-hold", ("warning", "lint"));
  ("name-not-a-command", ("warning", "lint"));
  ("llm-endpoint", ("note", "runtime"));
  ("guard-not-bwd", ("error", "internal"));
  ("guard-var-undeclared", ("error", "internal"));
  ("comment-missing", ("error", "internal"));
  ("var-untyped", ("error", "internal"));
  ("kind-unknown", ("error", "internal"));
  ("var-type-unknown", ("error", "retired")) ]

let gated_phases = [ "compile"; "kernel"; "admission"; "ground" ]

let hint code data =
  let g k = match List.assoc_opt k data with Some v -> v | None -> "" in
  match code with
  | "doc-missing" ->
    String.concat "" [ "add a %% doc line above "; g "rule"; ": the doc is the approved text unit, mandatory on every rule and link" ]
  | "containment-produce" ->
    String.concat "" [ "layer '"; g "layer"; "' may not produce "; g "pred"; " (namespace '"; g "namespace"; "'): read it with $"; g "pred"; ", or declare the atom in a namespace your layer owns" ]
  | "containment-consume" ->
    String.concat "" [ "layer '"; g "layer"; "' may not consume "; g "pred"; " (namespace '"; g "namespace"; "'): read it with $"; g "pred"; " instead of spending it" ]
  | "fact-var-conflict" ->
    String.concat "" [ g "var"; " sits at a "; g "type1"; " and a "; g "type2"; " position: rename one occurrence, or fix the predicate signature" ]
  | "var-type-conflict" ->
    String.concat "" [ g "var"; " sits at a "; g "type1"; " and a "; g "type2"; " position: rename one occurrence, or fix the predicate signature" ]
  | "var-untypable" ->
    String.concat "" [ g "var"; " occurs in no typed position: use it in an atom whose signature types it, or drop it" ]
  | "rhs-var-unbound" ->
    String.concat "" [ "a rule produces only what it read or consumed: bind "; g "var"; " in an atom on the left; a fresh value needs a bwd table or a constant" ]
  | "arity-mismatch" ->
    String.concat "" [ g "pred"; " takes "; g "expected"; " argument(s), got "; g "got"; ": match the declared signature" ]
  | "fact-not-bwd" ->
    String.concat "" [ "a fact is Horn knowledge: declare "; g "pred"; " with `bwd`, or make it an #init resource" ]
  | "link-post-bwd" ->
    String.concat "" [ "a link may not produce the Horn atom "; g "pred"; ": bwd predicates are knowledge, not state" ]
  | "const-not-in-type" ->
    String.concat "" [ "'"; g "const"; "' is not a constant of "; g "type"; ": add it to the type, or fix argument "; g "arg"; " of "; g "pred" ]
  | "fact-var-singleton" ->
    String.concat "" [ "if intended, name it Any"; g "var"; " (a leading Any marks a don't-care); otherwise repeat the variable where it belongs" ]
  | "weight-port-undeclared" ->
    String.concat "" [ "declare the port (`weight "; g "port"; "(...) reads "; "{"; "..."; "}"; ".`), or drop the @w reference" ]
  | "weight-arg-not-var" ->
    String.concat "" [ "pass rule variables to "; g "port"; ": "; g "arg"; " is not a variable of this rule" ]
  | "reads-formal-not-var" ->
    String.concat "" [ "the formals of weight "; g "port"; " must be variables (got "; g "formals"; ")" ]
  | "reads-persist-marker" ->
    String.concat "" [ "drop the $ in "; g "atom"; ": a reads scope is already read-only" ]
  | "reads-not-resource" ->
    String.concat "" [ "a reads scope names resource predicates only: declare "; g "pred"; " with `pred`, or drop it from the scope of "; g "port" ]
  | "reads-guard-not-bwd" ->
    String.concat "" [ "a reads guard must be a bwd predicate: declare "; g "pred"; " with `bwd`" ]
  | "reads-var-unbound" ->
    String.concat "" [ "bind "; g "var"; ": make it a formal of "; g "port"; ", or enumerate it with a guard" ]
  | "include-cycle" ->
    String.concat "" [ "break the include cycle at "; g "path" ]
  | "hiding-unknown" ->
    String.concat "" [ "hide a rule of "; g "unit"; " by its name, or take "; g "name"; " out of the list: a link or one alternative head is not a rule here" ]
  | "hiding-shadow" ->
    String.concat "" [ "give "; g "name"; " another name, or do not hide it from "; g "unit"; ": a rule is hidden or kept, never replaced" ]
  | "rule-duplicate" ->
    String.concat "" [ "rename this "; g "rule"; ": a stage's rule names are unique across its blocks and includes, and alternative heads reserve <name>-<k>" ]
  | "extends-no-base" ->
    String.concat "" [ "compile this pack against its base catalog "; g "base" ]
  | "family-member-unknown" ->
    String.concat "" [ "declare "; g "member"; " with `pred`, or take it out of family "; g "family"; ": a family's members are state predicates the host publishes" ]
  | "family-member-signature" ->
    String.concat "" [ "declare "; g "member"; " over ("; g "types"; "), as family "; g "family"; " is, or take it out: one member per tuple needs each over the same types (it is over ("; g "declared"; "))" ]
  | "invariant-member-signature" ->
    String.concat "" [ "declare "; g "member"; " over ("; g "types"; "), as invariant "; g "invariant"; " is, or take it out: a sum per tuple needs each member over the same types (it is over ("; g "declared"; "))" ]
  | "family-produced" ->
    String.concat "" [ "read "; g "members"; " with $ in "; g "rule"; ": family "; g "family"; " is the host's exclusive reading, no rule writes a member" ]
  | "negation-not-pair" ->
    String.concat "" [ "write the premise "; g "pred"; " reads in "; g "rule"; " as itself (with $), or declare the two-member family or invariant (sum 1, no arguments) it is one of: ~p is $q only for a pair" ]
  | "family-unread" ->
    String.concat "" [ "read a member of family "; g "family"; " in some rule, or drop the declaration: a family exists for its readers" ]
  | "invariant-member-unknown" ->
    String.concat "" [ "declare "; g "member"; " with `pred`, or take it out of invariant "; g "invariant" ]
  | "invariant-broken" ->
    String.concat "" [ "make "; g "rule"; " keep the sum of invariant "; g "invariant"; ": what it consumes of the members it produces again ("; g "delta"; " now)" ]
  | "invariant-init" ->
    String.concat "" [ "make the init hold exactly "; g "total"; " token(s) over "; g "members";
                       (if g "tuple" = "" then "" else " at (" ^ g "tuple" ^ ")");
                       " (it holds "; g "held"; "), or change the declared sum of "; g "invariant" ]
  | "state-dead-end" ->
    String.concat "" [ "give "; g "pred"; " a consumer (a release, a cancel, a done), list it as out or a status in the manifest, or drop the rule that produces it: a hold with no way on" ]
  | "state-unproduced" ->
    String.concat "" [ "produce "; g "pred"; " in some rule, hold it in #init, or list it as in or world-private in the manifest: nothing here makes it" ]
  | "rules-twin-body" ->
    String.concat "" [ "write "; g "rule"; " and "; g "twin"; " as one rule with alternative heads (`-o ( h1 @w a | h2 @w b )`): the sampler sums them as two weights with no declared ratio" ]
  | "report-ungated" ->
    String.concat "" [ "read $tick__gen(D, R, G) with the same G in "; g "rule"; ": a report carries the generation it answers, and a stale one must not act" ]
  | "stages-twice" ->
    String.concat "" [ "keep one `"; g "decl"; "` line in the spliced unit: the first met wins and the second ("; g "where"; ") is ignored" ]
  | "belief-in-safety" ->
    String.concat "" [ "a safety rule reads what is seen: read an observed class here, and leave "; g "pred"; " to a rule of another stage" ]
  | "enter-equals-hold" ->
    String.concat "" [ "let "; g "rule"; " hold "; g "state"; " on what the act does not move: drop "; g "cls"; " from it, and enter on a harder member of its family" ]
  | "name-not-a-command" ->
    String.concat "" [ "rename "; g "rule"; " to begin with a command of the manifest's `commands`, or give it a head" ]
  | "decl-duplicate" ->
    String.concat "" [ "a name is declared once per kind: remove this "; g "kind"; " declaration of "; g "name"; ", or rename it (first at "; g "first"; ")" ]
  | "mark-name-unknown" ->
    String.concat "" [ "declare "; g "name"; ", or fix the mark @"; g "mark"; " of "; g "pred"; " that names it" ]
  | "type-unknown" ->
    String.concat "" [ "declare "; g "type"; ", or fix the signature of "; g "pred"; " that names it" ]
  | "type-abstract" ->
    String.concat "" [ "the instance that includes this file completes "; g "type"; " with `type "; g "type"; " "; "{"; "…"; "}"; ".`: ground that instance" ]
  | "type-parent" ->
    String.concat "" [ "a subtype stands under one declared type: declare "; g "parent"; ", or take "; g "type"; " out from under it" ]
  | "guard-cyclic" ->
    String.concat "" [ "a guard over all of "; "{"; g "vars"; "}"; ", or a precomputed table, makes it acyclic; the program is still correct" ]
  | "pred-undeclared" ->
    String.concat "" [ "declare "; g "pred"; ": `pred "; g "pred"; "(...) : <namespace>.`" ]
  | "bwd-as-resource" ->
    String.concat "" [ g "pred"; " is a bwd predicate: use it as a guard premise only, never as a resource ("; g "mode"; ")" ]
  | "layer-unknown" ->
    String.concat "" [ "add "; g "layer"; " to the catalog's layers (...), or tag the rule with a declared layer" ]
  | "stage-unknown" ->
    String.concat "" [ "add "; g "stage"; " to stages (...)" ]
  | "link-stage-unknown" ->
    String.concat "" [ "declare both link stages ("; g "pre"; ", "; g "post"; ") in stages (...)" ]
  | "horn-head-not-bwd" ->
    String.concat "" [ "a Horn rule may only derive bwd predicates: declare "; g "pred"; " with `bwd`" ]
  | "horn-body-not-bwd" ->
    String.concat "" [ "the Horn world is closed: "; g "pred"; " must be a bwd predicate" ]
  | "pred-namespace-unknown" ->
    String.concat "" [ "declare namespace "; g "namespace"; ", or move "; g "pred"; " into a declared one" ]
  | "pred-resource-and-bwd" ->
    String.concat "" [ g "pred"; " is declared both `pred` and `bwd`: keep one" ]
  | "namespace-layer-unknown" ->
    String.concat "" [ "add "; g "layer"; " to layers (...), or drop it from namespace "; g "namespace" ]
  | "pack-redeclares" ->
    String.concat "" [ "a pack may only add: rename the pack's "; g "kind"; " "; g "name" ]
  | "pack-claims-base-namespace" ->
    String.concat "" [ "a pack owns only its own namespaces: put "; g "pred"; " in a namespace the pack declares" ]
  | "pack-adds-stage" ->
    String.concat "" [ "a pack may not add stage "; g "stage"; ": the stage set is the base's" ]
  | "pack-extends-closed" ->
    String.concat "" [ "declare "; g "parent"; " `open` in the base, or give "; g "type"; " no parent" ]
  | "interface-member" ->
    String.concat "" [ "name a `bwd` predicate with an argument of type "; g "type"; ", or one above or under it" ]
  | "interface-incomplete" ->
    String.concat "" [ "say it once for the type: `"; g "pred"; "(…, X, …) :- X : "; g "type"; ".`" ]
  | "interface-many" ->
    String.concat "" [ "leave one row of "; g "pred"; ": rows add up, so a type under "; g "type"; " has its rows too" ]
  | "type-open" ->
    String.concat "" [ "serve the rules (`metisc --rules`), or ground them over stated members (`--members "; g "type"; "=a,b`)" ]
  | "type-incomplete" ->
    String.concat "" [ "ground the instance that includes this file, or complete "; g "type"; " here with `type "; g "type"; " "; "{"; "…"; "}"; ".`" ]
  | "provenance-shape" ->
    String.concat "" [ "declare `provenance text \"<ref>\" \"<date>\".`: the formalization contract records its source" ]
  | "reads-undeclared" ->
    String.concat "" [ "add "; g "atom"; " to the port's reads scope, or stop reading it in the binding: the declared scope is the contract" ]
  | "state-budget" ->
    String.concat "" [ "lower the horizon (try: "; g "retry"; "), or this is clique-tree / factored territory" ]
  | "horn-nonground" ->
    String.concat "" [ "guard the unbound variable with a predicate that enumerates it" ]
  | "exact-unreachable" ->
    String.concat "" [ "the sampled counts stand; for exact numbers lower #steps or shrink the scene ("; g "reason"; ")" ]
  | "llm-endpoint" ->
    String.concat "" [ g "problem"; ": set [llm] endpoint in the config dot file, or pick one with `llm` (llm ollama MODEL [URL] | llm openrouter MODEL | llm anthropic [MODEL] | llm command:ARGV)" ]
  | _ -> ""
(* END GENERATED *)

let no_src = { s_loc = { file = ""; line = 0; col = 0; decl = "" };
               s_subject = []; s_context = []; s_layers = "" }

let layer_codes = [ "containment-produce"; "containment-consume";
                    "layer-unknown"; "namespace-layer-unknown" ]

let make code text src data =
  let severity = match List.assoc_opt code registry with
    | Some (s, _) -> s
    | None -> raise (Defect ("unregistered diagnostic code '" ^ code
                             ^ "'")) in
  let context =
    if List.mem code layer_codes && src.s_layers <> "" then
      src.s_context @ [ src.s_layers ]
    else src.s_context in
  if List.length context > context_cap then
    raise (Defect (Printf.sprintf
                     "%s @ %s: context of %d lines exceeds the cap of %d"
                     code src.s_loc.decl (List.length context)
                     context_cap));
  { code; severity; loc = src.s_loc; subject = src.s_subject; context;
    data; hint = hint code data; text }

let sink : t list ref = ref []
let reset () = sink := []
let emit d = sink := d :: !sink
let collected () = List.rev !sink

let render_text d =
  let b = Buffer.create 256 in
  if d.loc.line > 0 then begin
    let f = if d.loc.file = "" then "<input>"
      else Filename.basename d.loc.file in
    Buffer.add_string b
      (Printf.sprintf "%s %s @ %s:%d:%d (%s)\n" d.severity d.code f
         d.loc.line d.loc.col d.loc.decl)
  end else      (* no source position (runtime notes, header-level) *)
    Buffer.add_string b
      (Printf.sprintf "%s %s (%s)\n" d.severity d.code d.loc.decl);
  List.iter (fun s -> Buffer.add_string b ("  " ^ s ^ "\n")) d.subject;
  List.iter (fun c -> Buffer.add_string b ("  | " ^ c ^ "\n")) d.context;
  if d.hint <> "" then Buffer.add_string b ("  -> " ^ d.hint ^ "\n");
  Buffer.contents b

(* JSON string exactly as python json.dumps(ensure_ascii=False):
   escape the double quote, the backslash and control chars (short
   forms for newline, return, tab, backspace, formfeed; else u00XX);
   everything else raw *)
let json_str s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun c -> match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | '\b' -> Buffer.add_string b "\\b"
      | '\012' -> Buffer.add_string b "\\f"
      | c when Char.code c < 0x20 ->
        Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

let json_list l = "[" ^ String.concat "," (List.map json_str l) ^ "]"

let to_json d =
  Printf.sprintf
    "{\"code\":%s,\"severity\":%s,\"loc\":{\"file\":%s,\"line\":%d,\
     \"col\":%d,\"decl\":%s},\"subject\":%s,\"context\":%s,\
     \"data\":{%s},\"hint\":%s,\"text\":%s}"
    (json_str d.code) (json_str d.severity) (json_str d.loc.file)
    d.loc.line d.loc.col (json_str d.loc.decl) (json_list d.subject)
    (json_list d.context)
    (String.concat ","
       (List.map (fun (k, v) -> json_str k ^ ":" ^ json_str v) d.data))
    (json_str d.hint) (json_str d.text)
