(* SPDX-License-Identifier: Apache-2.0 *)
open Ast

exception Lang_error of string list

type weight_ref = {
  w_factor : string;
  w_args : string list;
  w_compl : bool }

type ports = {
  p_weights : (string * string list) list;
  p_reads : (string * Ast.read_pattern list) list;
  p_weight_refs : (string * weight_ref) list;
  p_guards : (string * string list) list;
  p_inputs : string list;
  p_outputs : string list }

let is_upper s = s <> "" && s.[0] >= 'A' && s.[0] <= 'Z'

let pattern (a : atom) : Catalog.pattern =
  (a.pred, List.map term_str a.terms)

(* python-dict semantics: assignment overwrites, lookup by key *)
let set_assoc k v l =
  if List.mem_assoc k l then List.remove_assoc k l @ [(k, v)]
  else l @ [(k, v)]

(* ordered insertion: first occurrence wins; conflict -> finding *)
let infer_vars ?emit ?(conflict_code = "var-type-conflict") ?(under = ( = )) name atoms
    sigs findings =
  let vars = ref [] in
  List.iter (fun (a : atom) ->
      match List.assoc_opt a.pred sigs with
      | None -> ()        (* kernel typecheck reports undeclared *)
      | Some sig_ ->
        if List.length sig_ <> List.length a.terms then begin
          let text = Printf.sprintf "%s: %s arity %d != declared %d"
              name a.pred (List.length a.terms) (List.length sig_) in
          match emit with
          | Some e -> e "arity-mismatch" text
                        [ ("pred", a.pred);
                          ("expected", string_of_int (List.length sig_));
                          ("got", string_of_int (List.length a.terms)) ]
          | None -> findings := text :: !findings
        end else
          List.iter2 (fun t ty -> match t with
              | TConst _ -> ()
              | TVar v ->
                (match List.assoc_opt v !vars with
                 | None -> vars := !vars @ [(v, ty)]
                 | Some ty0 when under ty0 ty -> ()
                 | Some ty0 when under ty ty0 ->    (* the narrower type, in its place *)
                   vars := List.map (fun (w, t) -> (w, if w = v then ty else t)) !vars
                 | Some ty0 ->
                   let text = Printf.sprintf
                       "%s: var %s typed both %s and %s" name v ty0 ty in
                   (match emit with
                    | Some e -> e conflict_code text
                                  [ ("var", v); ("type1", ty0);
                                    ("type2", ty) ]
                    | None -> findings := text :: !findings)))
            a.terms sig_)
    atoms;
  !vars

(* -- includes: literal splice, layers/stages adoption ----------------- *)

(* an include's file, the first of (the user's ruling, specialist-tree
   s-404d001f; spec/17 amendment 5; metispy compiler.include_path):
   (1) relative to the including file's directory; (2) relative to the
   catalog root the session runs in (the cwd-root rule: $METIS_CATALOG,
   else the cwd); (3) the toolchain's standard units, an `iface/NAME`
   under std_dir (); (4) under $METIS_HOME, the user's shared packages
   (unset: not searched). A miss names the places searched.
   include_place also returns the place: dir | root | std | home. *)

(* the standard units' directory (spec/17 amendment 5): iface/ beside
   the binary (<bindir>/../iface, the checkout's src/metisc), else the
   one compiled in (Std_dir.dir, written by the build) *)
let std_dir () =
  (* the native runtime reads /proc/self/exe: the binary's own path, links resolved *)
  let exe = Sys.executable_name in
  let exe = if Filename.is_relative exe then Filename.concat (Sys.getcwd ()) exe else exe in
  let beside = Filename.concat (Filename.dirname (Filename.dirname exe)) "iface" in
  List.find_opt (fun d -> Sys.file_exists d && Sys.is_directory d) [ beside; Std_dir.dir ]

let include_place spec base =
  let env k = match Sys.getenv_opt k with
    | Some v when v <> "" -> Some v
    | _ -> None in
  let root = match env "METIS_CATALOG" with
    | Some r -> r
    | None -> Sys.getcwd () in
  let is_file f = Sys.file_exists f && not (Sys.is_directory f) in
  let std = match std_dir () with
    | Some d when String.length spec > 6 && String.sub spec 0 6 = "iface/" ->
      Some (Filename.concat d (String.sub spec 6 (String.length spec - 6)))
    | _ -> None in
  let places = [ ("dir", Some (Filename.concat base spec), base, "the including file's directory");
                 ("root", Some (Filename.concat root spec), root, "the catalog root");
                 ("std", std, (match std_dir () with Some d -> d | None -> "none"), "the standard units");
                 ("home", Option.map (fun h -> Filename.concat h spec) (env "METIS_HOME"),
                  (match env "METIS_HOME" with Some h -> h | None -> "unset"), "METIS_HOME") ] in
  match List.find_map (fun (tag, f, _, _) -> match f with
      | Some f when is_file f -> Some (tag, f)
      | _ -> None) places with
  | Some h -> h
  | None ->
    let where (_, _, d, why) = Printf.sprintf "%s (%s)" d why in
    raise (Lang_error [ Printf.sprintf "include '%s': not under %s" spec
                          (String.concat ", " (List.map where places)) ])

let include_path spec base = snd (include_place spec base)

(* every include of a source, transitively, in first-seen order: (the
   include's string, its place, its file) — what --keys and --interface
   print, so a key never rests on an unprinted environment *)
let include_list (c : Ast.catalog) base_dir =
  let out = ref [] in
  let rec go (c : Ast.catalog) base seen =
    List.iter (function
        | DInclude (p, hiding) ->
          let (tag, path) = include_place p base in
          if not (List.mem path seen) then begin
            if not (List.exists (fun (_, _, q, h) -> q = path && h = hiding) !out) then
              out := (p, tag, path, hiding) :: !out;
            go (Parser.parse_file path) (Filename.dirname path) (path :: seen)
          end
        | _ -> ())
      c.cdecls in
  go c base_dir [];
  List.rev !out

(* spec/18 §3: the splice minus the rules named. Links are not rules here (hiding one would hide the stage it leads
   to), and a rule name takes all its alternative heads. *)
let hide_rules p hiding l d (inc : Ast.catalog) =
  let names = List.concat_map (function
      | DStage s -> List.map (fun r -> rule_base r.rname) s.srules
      | _ -> []) inc.cdecls in
  List.iter (fun n ->
      if not (List.mem n names) then begin
        let known = List.sort_uniq compare names in
        let text = Printf.sprintf "`hiding` names no rule of '%s': '%s'; the unit's rules are %s" p n
            (String.concat " " known) in
        Diag.emit (Diag.make "hiding-unknown" text
                     { Diag.s_loc = { Diag.file = l.file; line = l.line; col = l.col; decl = "include/" ^ p };
                       s_subject = [ decl_line d ]; s_context = []; s_layers = "" }
                     [ ("unit", p); ("name", n) ]);
        raise (Lang_error [ text ])
      end) hiding;
  List.map (function
      | DStage s -> DStage { s with srules = List.filter (fun r -> not (List.mem (rule_base r.rname) hiding)) s.srules }
      | d -> d) inc.cdecls

(* a hidden rule named again beside its include is the override spec/18 §4 rejects *)
let check_shadow decls (p, hidden, l, d) =
  List.iter (function
      | DStage s ->
        List.iter (fun r ->
            let n = rule_base r.rname in
            if List.mem n hidden then begin
              let text = Printf.sprintf "rule %s is hidden from '%s' and named again: a rule is not replaced" n p in
              Diag.emit (Diag.make "hiding-shadow" text
                           { Diag.s_loc = { Diag.file = l.file; line = l.line; col = l.col; decl = "include/" ^ p };
                             s_subject = [ decl_line d ]; s_context = []; s_layers = "" }
                           [ ("unit", p); ("name", n) ]);
              raise (Lang_error [ text ])
            end) s.srules
      | _ -> ()) decls

(* one space of names in a program, rules and links, across stages, blocks and includes (spec/18 §4): the parser sees one
   block. A rule with alternative heads holds its name and each <name>-<k>. *)
let check_duplicate pairs =
  let seen = Hashtbl.create 16 and heads = Hashtbl.create 16 and links = Hashtbl.create 16
  and rules = Hashtbl.create 16 in
  let mixed n file line col decl subject =
    let text = Printf.sprintf "rule %s is named twice, as a rule and a stage link: a rule is final, and a second one is not added" n in
    Diag.emit (Diag.make "rule-duplicate" text
                 { Diag.s_loc = { Diag.file = file; line; col; decl };
                   s_subject = [ subject ]; s_context = []; s_layers = "" }
                 [ ("rule", n); ("stage", "links") ]);
    raise (Lang_error [ text ]) in
  List.iter (function
      | (DLink l as d), (at : loc) ->
        if Hashtbl.mem rules l.lname then mixed l.lname at.file at.line at.col ("qui/" ^ l.lname) (decl_line d);
        if Hashtbl.mem links l.lname then begin
          let text = Printf.sprintf "rule %s is named twice among the stage links: a rule is final, and a second one is not added" l.lname in
          Diag.emit (Diag.make "rule-duplicate" text
                       { Diag.s_loc = { Diag.file = at.file; line = at.line; col = at.col;
                                        decl = "qui/" ^ l.lname };
                         s_subject = [ decl_line d ]; s_context = []; s_layers = "" }
                       [ ("rule", l.lname); ("stage", "links") ]);
          raise (Lang_error [ text ])
        end;
        Hashtbl.add links l.lname ()
      | DStage s, _ ->
        List.iter (fun r ->
            let base = rule_base r.rname in
            let first = match Hashtbl.find_opt seen r.rname with
              | Some st -> Some st
              | None when base <> r.rname -> Hashtbl.find_opt seen base
              | None -> if Hashtbl.mem heads r.rname then Some (Hashtbl.find heads r.rname) else None in
            (match first with
             | None -> ()
             | Some st ->
              let where = if st = s.sname then "in stage " ^ s.sname
                else Printf.sprintf "in stages %s and %s" st s.sname in
              let text = Printf.sprintf "rule %s is named twice %s: a rule is final, and a second one is not added" r.rname where in
              Diag.emit (Diag.make "rule-duplicate" text
                           { Diag.s_loc = { Diag.file = r.rloc.file; line = r.rloc.line; col = r.rloc.col;
                                            decl = s.sname ^ "/" ^ r.rname };
                             s_subject = [ rule_line r ]; s_context = []; s_layers = "" }
                           [ ("rule", r.rname); ("stage", s.sname) ]);
              raise (Lang_error [ text ]));
            if Hashtbl.mem links r.rname then
              mixed r.rname r.rloc.file r.rloc.line r.rloc.col (s.sname ^ "/" ^ r.rname) (rule_line r);
            if Hashtbl.mem links (rule_base r.rname) then
              mixed (rule_base r.rname) r.rloc.file r.rloc.line r.rloc.col (s.sname ^ "/" ^ r.rname) (rule_line r);
            Hashtbl.add rules r.rname ();
            Hashtbl.add rules (rule_base r.rname) ();
            if base <> r.rname then Hashtbl.replace heads base s.sname;
            Hashtbl.replace seen r.rname s.sname) s.srules
      | _ -> ()) pairs

(* the file an include names, whatever path leads to it (spec 00 §4, include once): its real directory, which the
   system gives for the working directory, and its name. Never the path's own text with `..` folded: through a linked
   directory that text can name another file. A linked FILE keeps its own name, so it is another unit. *)
let file_id path =
  match Sys.getcwd () with
  | exception Sys_error _ -> path
  | here ->
    (match Sys.chdir (Filename.dirname path) with
     | exception Sys_error _ -> path
     | () ->
       let dir = try Sys.getcwd () with Sys_error _ -> Filename.dirname path in
       Sys.chdir here;
       Filename.concat dir (Filename.basename path))

(* TAKEN: the units already spliced, by file_id. PLAIN: nothing is hidden on the way here. A unit met again is spliced
   once only when both ways to it are plain: under a hiding its rules may not be the same, so there the splice stays
   literal, and what comes twice is refused as before (spec 00 §4). *)
let rec resolve_in taken plain (c : Ast.catalog) base_dir seen =
  let layers = ref c.clayers and stages = ref c.cstages and hid = ref [] in
  let pairs = List.concat_map (fun (d, l) -> match d with
      | DInclude (p, hiding) ->
        let path = include_path p base_dir in
        if List.mem path seen then begin
          let text = Printf.sprintf "include cycle at %s" p in
          Diag.emit (Diag.make "include-cycle" text
                       { Diag.s_loc = { Diag.file = l.file; line = l.line;
                                        col = l.col;
                                        decl = "include/" ^ p };
                         s_subject = [ decl_line d ]; s_context = [];
                         s_layers = "" }
                       [ ("path", p) ]);
          raise (Lang_error [ text ])
        end;
        let plain = plain && hiding = [] in
        let id = file_id path in
        let again = plain && List.mem id !taken in
        let inc = Parser.parse_file path in
        let (inc, inner) = resolve_in taken plain inc (Filename.dirname path)
            (path :: seen) in
        if !layers = [] then layers := inc.clayers;
        if !stages = [] then stages := inc.cstages;
        hid := (p, hiding @ inner, l, d) :: !hid;
        if again then []
        else begin
          if plain then taken := id :: !taken;
          List.combine (hide_rules p hiding l d inc) inc.cdecl_locs
        end
      | d -> [(d, l)])
      (List.combine c.cdecls c.cdecl_locs) in
  let decls = List.map fst pairs in
  List.iter (check_shadow decls) (List.rev !hid);
  check_duplicate pairs;
  ({ c with clayers = !layers; cstages = !stages;
            cdecls = decls; cdecl_locs = List.map snd pairs },
   List.concat_map (fun (_, h, _, _) -> h) !hid)

(* -- `~p`, the other member of a pair (spec/00 §5b) ------------------- *)

(* A family the host publishes exactly-one-of, or an invariant summing to
   1, with two members p and q: in every reachable state one of them
   holds, so `~p` in a premise is `$q`, read. A pair over no types holds
   one member PREDICATE overall (metispy's `trace families` counts any
   atom of a member), so it is exact only when neither member takes
   arguments: `~p(a)` would not be `$q(a)`. A pair over types
   (`family NAME(t, u) (p q).`, each member declared over (t, u)) holds
   one member per tuple, so `~p(X, Y)` is `$q(X, Y)`, its arguments passed
   through. The rewrite runs on the resolved program (resolve_includes)
   and again in compile with the base's pairs; what is left is the
   finding `negation-not-pair`. Nothing of it is in the canonical key, the
   wire or the runtime. *)
type pair_ctx = {
  px_fams : (string * string list * string list) list;
  px_invs : (string * string list * int * string list) list;
  px_sigs : (string * string list) list }

let pair_ctx_of decls = {
  px_fams = List.filter_map (function DFamily (n, ms, ts) -> Some (n, ms, ts) | _ -> None) decls;
  px_invs = List.filter_map (function DInvariant (n, ms, t, ts) -> Some (n, ms, t, ts) | _ -> None) decls;
  px_sigs = List.filter_map (function
      | DPred (n, args, _, _) -> Some (n, args) | DBwd (n, args) -> Some (n, args) | _ -> None) decls }

(* p's partner, or why `~p` names none *)
let negation_partner ctx (a : atom) : (string, string) result =
  let p = a.pred in
  let pairs =
    List.filter_map (fun (_, ms, ts) -> match ms with
        | [ x; y ] -> Some (x, y, ts) | _ -> None) ctx.px_fams
    @ List.filter_map (fun (_, ms, t, ts) -> match ms, t with
        | [ x; y ], 1 -> Some (x, y, ts) | _ -> None) ctx.px_invs in
  let partners = List.sort_uniq compare (List.filter_map (fun (x, y, _) ->
      if x = p then Some y else if y = p then Some x else None) pairs) in
  match partners with
  | [ q ] ->
    let over = List.fold_left (fun acc (x, y, ts) ->
        if ts <> [] && ((x = p && y = q) || (x = q && y = p)) then ts else acc) [] pairs in
    let takes n = match List.assoc_opt n ctx.px_sigs with
      | Some (_ :: _) -> true | _ -> false in
    if over <> [] then begin
      if List.length a.terms = List.length over then Ok q
      else Error (Printf.sprintf "~%s: '%s' and '%s' are a pair over (%s): ~%s takes %d argument(s)"
                    (atom_str a) p q (String.concat ", " over) p (List.length over))
    end
    else if a.terms <> [] || takes p || takes q then
      Error (Printf.sprintf
               "~%s: '%s' and '%s' are a pair over no types, one member overall, not one per argument: ~%s is not %s; declare the pair over its types to read it per tuple"
               (atom_str a) p q (atom_str a) (atom_str { a with pred = q; persist = true }))
    else Ok q
  | [] ->
    let in_fam = List.find_opt (fun (_, ms, _) -> List.mem p ms) ctx.px_fams in
    let in_inv = List.find_opt (fun (_, ms, _, _) -> List.mem p ms) ctx.px_invs in
    Error (match in_fam, in_inv with
        | Some (n, ms, _), _ ->
          Printf.sprintf "~%s: family %s has %d members, not two: no one member is the other"
            p n (List.length ms)
        | None, Some (n, ms, _, _) when List.length ms <> 2 ->
          Printf.sprintf "~%s: invariant %s has %d members, not two: no one member is the other"
            p n (List.length ms)
        | None, Some (n, _, t, _) ->
          Printf.sprintf "~%s: invariant %s sums to %d, not 1: both members may hold, or neither"
            p n t
        | None, None ->
          Printf.sprintf "~%s: '%s' is in no family or invariant of two members: declare the pair it is one of"
            (atom_str a) p)
  | qs ->
    Error (Printf.sprintf "~%s: '%s' is in pairs with %s: ~ names no one member"
             p p (String.concat " and " (List.map (Printf.sprintf "'%s'") qs)))

let negate_pairs ctx (c : catalog) =
  let fix (r : rule) = { r with rbody = List.map (function
      | BNot a as e -> (match negation_partner ctx a with
          | Ok q -> BAtom { pred = q; terms = a.terms; persist = true }
          | Error _ -> e)
      | e -> e) r.rbody } in
  { c with cdecls = List.map (function
        | DStage s -> DStage { s with srules = List.map fix s.srules }
        | d -> d) c.cdecls }

let resolve_includes c base_dir =
  let r = fst (resolve_in (ref []) true c base_dir []) in
  negate_pairs (pair_ctx_of r.cdecls) r

(* -- compilation ------------------------------------------------------ *)

(* a declaration's diagnostic slice (spec 08 D0; mirrors metispy
   compiler._Vocab.source): subject = its %% doc lines + one canonical
   line; context = the subject's preds in source order, first
   occurrence -> their namespaces -> their types as name + cardinality;
   the layers line rides separately *)
let source_of decls layers (l : Ast.loc) decl doc line (atoms : atom list) =
  let subject =
    (if doc = "" then []
     else List.map (fun x -> "%% " ^ x) (String.split_on_char '\n' doc))
    @ [ line ] in
  let find_pred n = List.find_opt (function
      | DPred (m, _, _, _) | DBwd (m, _) -> m = n | _ -> false) decls in
  let pdecls = List.fold_left (fun acc (a : atom) ->
      match find_pred a.pred with
      | Some d when not (List.memq d acc) -> acc @ [ d ]
      | _ -> acc) [] atoms in
  let ctx = ref (List.map decl_line pdecls) in
  let seen_ns = ref [] in
  List.iter (function
      | DPred (_, _, sp, _) when not (List.mem sp !seen_ns) ->
        (match List.find_opt (function
             | DNamespace (n, _, _) -> n = sp | _ -> false) decls with
         | Some nd -> seen_ns := !seen_ns @ [ sp ];
           ctx := !ctx @ [ decl_line nd ]
         | None -> ())
      | _ -> ()) pdecls;
  let seen_ty = ref [] in
  List.iter (fun d ->
      let args = match d with
        | DPred (_, a, _, _) | DBwd (_, a) -> a | _ -> [] in
      List.iter (fun ty ->
          if not (List.mem ty !seen_ty) then
            match List.find_opt (function
                | DType (n, _, _) -> n = ty | _ -> false) decls with
            | Some (DType (_, cs, _)) ->
              seen_ty := !seen_ty @ [ ty ];
              ctx := !ctx @ [ Printf.sprintf "type %s: %d constants" ty
                                (List.length cs) ]
            | _ -> ()) args) pdecls;
  { Diag.s_loc = { Diag.file = l.file; line = l.line; col = l.col; decl };
    s_subject = subject; s_context = !ctx;
    s_layers = if layers = [] then ""
      else Printf.sprintf "layers (%s)." (String.concat " " layers) }

(* the slice of a vocabulary declaration (catalog-level / admission
   diagnostics; mirrors metispy _Vocab.decl_source): subject = the
   decl itself; context = what it references (a pred's namespace, its
   arg types as name + cardinality) *)
let decl_source decls layers (l : Ast.loc) decl d =
  let ctx = ref [] in
  (match d with
   | DPred (_, _, sp, _) ->
     (match List.find_opt (function
          | DNamespace (n, _, _) -> n = sp | _ -> false) decls with
      | Some nd -> ctx := [ decl_line nd ]
      | None -> ())
   | _ -> ());
  (match d with
   | DPred (_, args, _, _) | DBwd (_, args) ->
     let seen = ref [] in
     List.iter (fun ty ->
         if not (List.mem ty !seen) then
           match List.find_opt (function
               | DType (n, _, _) -> n = ty | _ -> false) decls with
           | Some (DType (_, cs, _)) ->
             seen := !seen @ [ ty ];
             ctx := !ctx @ [ Printf.sprintf "type %s: %d constants" ty
                               (List.length cs) ]
           | _ -> ()) args
   | _ -> ());
  { Diag.s_loc = { Diag.file = l.file; line = l.line; col = l.col; decl };
    s_subject = [ decl_line d ]; s_context = !ctx;
    s_layers = if layers = [] then ""
      else Printf.sprintf "layers (%s)." (String.concat " " layers) }

(* the diagnostics of the last compile — and of a pack admission run
   right after it (Catalog.admit emits into the same sink) *)
let diagnostics () = Diag.collected ()

(* a CONSTANT in an argument position must be a member of the type
   that position declares (`eq(red,n7)` with eq(nat,nat): finding);
   positions whose type is not declared here are skipped — the kernel
   typecheck reports undeclared types (metispy: _check_consts) *)
(* a type's constants as a set, built once per compile; the first
   declaration of a name wins, as List.assoc_opt over the list did *)
let type_members types =
  let t = Hashtbl.create 16 in
  List.iter (fun (ty, cs) ->
      if not (Hashtbl.mem t ty) then begin
        let m = Hashtbl.create (List.length cs) in
        List.iter (fun c -> Hashtbl.replace m c ()) cs;
        Hashtbl.add t ty m
      end)
    types;
  t

let check_consts ?emit where (atoms : atom list) sigs members findings =
  List.iter (fun (a : atom) ->
      match List.assoc_opt a.pred sigs with
      | Some sig_ when List.length sig_ = List.length a.terms ->
        List.iteri (fun i (t, ty) ->
            match t, Hashtbl.find_opt members ty with
            | TConst c, Some cs when not (Hashtbl.mem cs c) ->
              let text = Printf.sprintf
                  "%s: constant '%s' is not a %s (%s argument %d)"
                  where c ty a.pred (i + 1) in
              (match emit with
               | Some e -> e "const-not-in-type" text
                             [ ("const", c); ("type", ty); ("pred", a.pred);
                               ("arg", string_of_int (i + 1)) ]
               | None -> findings := text :: !findings)
            | _ -> ())
          (List.combine a.terms sig_)
      | _ -> ())
    atoms

(* the guard hypergraph's GYO reduction (spec 14 §1.2, eval-perf P11):
   one edge per guard atom, its variables; drop every variable in one
   edge only, then every edge empty or inside another, until nothing
   changes. Acyclic iff no edge remains; else the residual variables,
   sorted — a cyclic guard body is AGM-bounded, not output-linear *)
let guard_cycle (guards : atom list) =
  let vars (a : atom) =
    List.sort_uniq compare
      (List.filter_map (function TVar v -> Some v | TConst _ -> None)
         a.terms) in
  let subset a b = List.for_all (fun v -> List.mem v b) a in
  let rec reduce edges =
    let occ v = List.length (List.filter (List.mem v) edges) in
    let pruned = List.filter (fun e -> e <> [])
        (List.map (List.filter (fun v -> occ v > 1)) edges) in
    (* of two equal edges the later stays *)
    let rec drop acc = function
      | [] -> List.rev acc
      | e :: rest ->
        if List.exists (subset e) (acc @ rest) then drop acc rest
        else drop (e :: acc) rest in
    let next = drop [] pruned in
    if next = edges then edges else reduce next in
  match reduce (List.filter (fun e -> e <> []) (List.map vars guards)) with
  | [] -> None
  | es -> Some (List.sort_uniq compare (List.concat es))

let emit_guard_cycle emit name guards =
  match guard_cycle guards with
  | None -> ()
  | Some vs ->
    emit "guard-cyclic"
      (Printf.sprintf "%s: its guards form a cycle over %s: grounding it \
                       is AGM-bounded, not output-linear"
         name (String.concat ", " vs))
      [ ("rule", name); ("vars", String.concat " " vs) ]

(* advisory, never gating; reset by every compile (metispy:
   CatalogDoc.warnings) *)
let last_warnings : string list ref = ref []
let warnings () = !last_warnings

(* a var occurring ONCE in a fact is almost always a typo
   (`plus(n0,N,M).` meant N twice): it silently means 'every value'.
   A deliberate don't-care is named Any or Any<Name> (the Ceptre
   corpus's own spelling) and stays silent. *)
let singleton_fact_vars (a : atom) sigs =
  let sig_ = match List.assoc_opt a.pred sigs with
    | Some s -> s | None -> [] in
  let names = List.filter_map (function
      | TVar v -> Some v | TConst _ -> None) a.terms in
  let starts_any v =
    String.length v >= 3 && String.sub v 0 3 = "Any" in
  List.concat (List.mapi (fun i t ->
      match t with
      | TVar v when List.length (List.filter (( = ) v) names) = 1
                    && not (starts_any v) ->
        let ty = match List.nth_opt sig_ i with
          | Some ty -> ty | None -> "value" in
        [ (Printf.sprintf
             "fact %s: var %s occurs once, so the fact holds for every \
              %s \xe2\x80\x94 if intended, name it Any%s (a leading Any \
              marks a don't-care)" (atom_str a) v ty v, v, ty) ]
      | _ -> []) a.terms)

let compile ?base (cat : Ast.catalog) : Catalog.t * ports =
  last_warnings := [];
  Diag.reset ();
  let findings = ref [] in
  let fail_now msgs = raise (Lang_error msgs) in
  if List.exists (function DInclude _ -> true | _ -> false)
      cat.cdecls then
    fail_now ["unresolved include — call resolve_includes first"];
  (match cat.cextends, base with
   | Some e, None ->
     let text = Printf.sprintf
         "catalog extends '%s' but no base catalog was provided" e in
     Diag.emit (Diag.make "extends-no-base" text
                  { Diag.s_loc = { Diag.file = ""; line = 0; col = 0;
                                   decl = "catalog/" ^ cat.cname };
                    s_subject = [ Printf.sprintf "extends %s." e ];
                    s_context = []; s_layers = "" }
                  [ ("base", e) ]);
     fail_now [ text ]
   | _ -> ());
  let (base_sigs, inherited_bwd, base_layers, base_stages,
       base_preds, base_types, base_tree) =
    match base with
    | Some ((bcat : Catalog.t), (bsrc : Ast.catalog)) ->
      (List.filter_map (function
           | DPred (n, args, _, _) -> Some (n, args)
           | DBwd (n, args) -> Some (n, args)
           | _ -> None)
          bsrc.cdecls,
       bcat.k_bwd, bcat.k_layers, bcat.k_stages, bcat.k_preds,
       bcat.k_types, bcat.k_tree)
    | None -> ([], [], [], [], [], [], []) in
  (* the base's types: every name it declares (abstract ones included)
     resolves a signature; only the defined ones carry members to check
     a constant against *)
  (* `~p` over the base's pairs too (a pack's premise over its base's
     family); what is left is a finding at its rule, below *)
  let neg_ctx =
    let own = pair_ctx_of cat.cdecls in
    match base with
    | Some ((bcat : Catalog.t), _) ->
      { px_fams = bcat.k_families @ own.px_fams;
        px_invs = bcat.k_invariants @ own.px_invs;
        px_sigs = base_sigs @ own.px_sigs }
    | None -> own in
  let cat = negate_pairs neg_ctx cat in
  let base_names = List.map fst base_types in
  let base_types = match base with
    | Some ((bcat : Catalog.t), _) ->
      List.filter (fun (t, _) -> not (List.mem t bcat.k_abstract))
        base_types
    | None -> [] in

  let vocab = cat.cdecls @ (match base with
      | Some (_, bsrc) -> bsrc.cdecls | None -> []) in
  let src_of = source_of vocab
      (if cat.clayers <> [] then cat.clayers else base_layers) in
  (* emit src code text data: the legacy finding (or warning) + the
     structured diagnostic, at the same point (metispy `emitter`) *)
  let emitter src code text data =
    let d = Diag.make code text src data in
    Diag.emit d;
    if d.Diag.severity = "error" then findings := text :: !findings
    else last_warnings := !last_warnings @ [ text ] in
  let decl_locs = List.combine cat.cdecls cat.cdecl_locs in
  (* decl-duplicate (a pre-pass, before sweep 1): one name, one
     declaration per kind — a second pred/bwd/type/namespace/port of a
     name is a finding at the SECOND occurrence (mirrors metispy) *)
  let first_seen = ref [] in
  List.iter (fun (d, (l : Ast.loc)) ->
      let kn = match d with
        | DPred (n, _, _, _) -> Some ("pred", n)
        | DBwd (n, _) -> Some ("bwd", n)
        | DType (n, _, _) -> Some ("type", n)
        | DNamespace (n, _, _) -> Some ("namespace", n)
        | DPort { pname; _ } -> Some ("port", pname)
        | _ -> None in
      match kn with
      | None -> ()
      | Some (kind, name) ->
        (match List.assoc_opt (kind, name) !first_seen with
         | None -> first_seen := !first_seen @ [ ((kind, name), l) ]
         | Some (l0 : Ast.loc) ->
           let where = Printf.sprintf "%s:%d"
               (if l0.file = "" then "<input>"
                else Filename.basename l0.file) l0.line in
           emitter
             (decl_source vocab
                (if cat.clayers <> [] then cat.clayers else base_layers)
                l (kind ^ "/" ^ name) d)
             "decl-duplicate"
             (Printf.sprintf "%s '%s' declared twice (first at %s)" kind
                name where)
             [ ("kind", kind); ("name", name); ("first", where) ]))
    decl_locs;

  (* sweep 1: vocabulary, ports (decl order) *)
  let types = ref [] and tree = ref base_tree and namespaces = ref [] in
  let preds = ref [] and sigs = ref base_sigs and bwd = ref [] in
  let p_weights = ref [] and p_reads = ref [] in
  let p_guards = ref [] and p_inputs = ref [] and p_outputs = ref [] in
  List.iter (fun d -> match d with
      | DType (n, cs, k) ->
        types := !types @ [(n, cs)];
        tree := set_assoc n (k.parent, k.opened, cs) !tree
      | DNamespace (n, prod, cons) ->
        let cons = match cons with Some c -> c | None -> prod in
        namespaces := !namespaces @ [(n, (prod, cons))]
      | DPred (n, args, space, _) ->
        preds := !preds @ [(n, space)];
        sigs := set_assoc n args !sigs
      | DBwd (n, args) ->
        bwd := !bwd @ [n];
        sigs := set_assoc n args !sigs
      | DPort { pkind = Weight; pname; pargs; preads } ->
        p_weights := !p_weights @ [(pname, pargs)];
        (match preads with
         | Some ps -> p_reads := !p_reads @ [(pname, ps)]
         | None -> ())
      (* guard/input/output: declared only — the B manifest *)
      | DPort { pkind = Guard; pname; pargs; _ } ->
        p_guards := set_assoc pname pargs !p_guards
      | DPort { pkind = Input; pname; _ } ->
        p_inputs := !p_inputs @ [pname]
      | DPort { pkind = Output; pname; _ } ->
        p_outputs := !p_outputs @ [pname]
      | _ -> ())
    cat.cdecls;

  (* a pred's marks (spec 00 §pred): the language gives them no meaning, but a mark's argument names something
     declared: a pred, a bwd, a type or one of its constants (@ends(pursuing): a typo is a finding, not a no-op) *)
  let known x = List.mem_assoc x !preds || List.mem x !bwd || List.mem_assoc x !types
                || List.exists (fun (_, cs) -> List.mem x cs) !types
                || List.mem_assoc x base_sigs || List.mem x base_names in
  List.iter (fun (d, l) -> match d with
      | DPred (n, _, _, marks) ->
        List.iter (fun (m, args) -> List.iter (fun a ->
            if not (known a) then
              emitter (decl_source vocab (if cat.clayers <> [] then cat.clayers else base_layers) l ("pred/" ^ n) d)
                "mark-name-unknown"
                (Printf.sprintf "pred %s: its mark @%s names '%s', which is not declared" n m a)
                [ ("pred", n); ("mark", m); ("name", a) ]) args) marks
      | _ -> ())
    decl_locs;

  (* abstract types (spec 12): `types (...)` names a type that a `type t
     {...}` anywhere in the spliced unit (or the base) completes; one
     left abstract is in the signature with no constants -- an advisory
     here, a finding when the unit is grounded. A signature naming a
     type nobody declared is type-unknown, once per type, at the first
     signature naming it (mirrors metispy compile_catalog) *)
  let lay = if cat.clayers <> [] then cat.clayers else base_layers in
  let abstract = ref [] in
  List.iter (fun (d, l) -> match d with
      | DTypes ns ->
        List.iter (fun t ->
            if not (List.mem_assoc t !types) && not (List.mem t base_names)
               && not (List.mem_assoc t !abstract) then
              abstract := !abstract @ [ (t, (d, l)) ]) ns
      | _ -> ())
    decl_locs;
  let declared t = List.mem_assoc t !types || List.mem t base_names
                   || List.mem_assoc t !abstract in
  let named = ref [] in
  List.iter (fun (d, l) ->
      let sig_ = match d with
        | DPred (n, args, _, _) -> Some ("pred", n, args)
        | DBwd (n, args) -> Some ("bwd", n, args)
        | _ -> None in
      match sig_ with
      | None -> ()
      | Some (kind, n, args) ->
        List.iter (fun t ->
            if not (declared t) && not (List.mem t !named) then begin
              named := !named @ [ t ];
              emitter (decl_source vocab lay l (kind ^ "/" ^ n) d)
                "type-unknown"
                (Printf.sprintf "%s %s: '%s' is not a type \xe2\x80\x94 \
                                 declare it: `types (%s).` when an \
                                 instance completes it, or `type %s \
                                 {\xe2\x80\xa6}`." kind n t t t)
                [ ("pred", n); ("type", t) ]
            end) args)
    decl_locs;
  let abstract_src = List.map (fun (t, (d, l)) ->
      (t, decl_source vocab lay l ("types/" ^ t) d)) !abstract in
  List.iter (fun (t, (d, _)) ->
      let line = decl_line d in
      emitter (List.assoc t abstract_src) "type-abstract"
        (Printf.sprintf "type '%s' is abstract (%s): this unit grounds \
                         only through an instance that completes it" t
           (String.sub line 0 (String.length line - 1)))
        [ ("type", t) ])
    !abstract;
  (* the type tree (spec 21): every parent declared, no type below itself;
     then a type's constants are its own and its subtypes' *)
  List.iter (fun (d, l) -> match d with
      | DType (n, _, { parent = Some p; _ }) ->
        let rec above seen t = match List.assoc_opt t !tree with
          | Some (Some q, _, _) -> List.mem q seen || above (q :: seen) q
          | _ -> false in
        let bad = if not (declared p) then Some "which is not a type"
          else if above [ n ] n then Some "which is under it" else None in
        Option.iter (fun why ->
            tree := List.map (fun (t, (q, o, cs)) -> (t, ((if t = n then None else q), o, cs))) !tree;
            emitter (decl_source vocab lay l ("type/" ^ n) d) "type-parent"
              (Printf.sprintf "type '%s' is put under '%s', %s" n p why)
              [ ("type", n); ("parent", p) ]) bad
      | _ -> ()) decl_locs;
  let tree = !tree in
  types := List.map (fun (t, _) -> (t, Catalog.members tree t)) !types;
  let base_types = List.map (fun (t, cs) ->
      (t, if List.exists (fun (_, (p, _, _)) -> p = Some t) tree then Catalog.members tree t else cs))
      base_types in
  let infer_vars = infer_vars ~under:(Catalog.under tree) in
  (* `X : t` is a static atom of one argument, typed t *)
  sigs := !sigs @ List.map (fun t -> (":" ^ t, [ t ]))
      (List.sort_uniq compare (List.map fst !types @ base_names @ List.map fst !abstract));
  (* an interface names a type, and static predicates that take its members *)
  let interfaces = List.filter_map (fun (d, l) -> match d with
      | DInterface (n, t, ps, marks) ->
        let say = emitter (decl_source vocab lay l ("interface/" ^ n) d) in
        if not (declared t) then begin
          say "type-unknown" (Printf.sprintf "interface %s: '%s' is not a type" n t)
            [ ("pred", "interface " ^ n); ("type", t) ]; None
        end else begin
          let ok = List.filter (fun p ->
              let fits = (List.mem p !bwd || List.mem p inherited_bwd)
                         && Catalog.position tree t (Option.value ~default:[] (List.assoc_opt p !sigs)) <> None in
              if not fits then
                say "interface-member"
                  (Printf.sprintf "interface %s: '%s' is no static predicate over %s" n p t)
                  [ ("interface", n); ("pred", p); ("type", t) ];
              fits) ps in
          Some (n, t, ok, List.filter (fun (p, _) -> List.mem p ok) marks)
        end
      | _ -> None) decl_locs in
  let is_bwd p = List.mem p !bwd || List.mem p inherited_bwd || is_type_atom p in
  let known_pred p =
    List.mem_assoc p !preds || List.mem_assoc p base_preds in


  (* read-scope validation (00-language-spec §5.2) *)
  List.iter (fun (factor, pats) ->
      let (pd, pl) = List.find (fun (d, _) -> match d with
          | DPort { pname; _ } -> pname = factor | _ -> false) decl_locs in
      let emit = emitter (src_of pl ("weight/" ^ factor) "" (decl_line pd)
                            (List.concat_map (fun (p : read_pattern) ->
                                 p.ratom :: p.rguards) pats)) in
      let formals = List.assoc factor !p_weights in
      let bad = List.filter (fun a -> not (is_upper a)) formals in
      if bad <> [] then
        emit "reads-formal-not-var"
          (Printf.sprintf "weight %s: reads needs var formals, got %s"
             factor (String.concat "," bad))
          [ ("port", factor); ("formals", String.concat "," bad) ];
      List.iter (fun (pat : read_pattern) ->
          List.iter (fun (a : atom) ->
              if a.persist then
                emit "reads-persist-marker"
                  (Printf.sprintf "weight %s: $ marker in reads %s" factor
                     (atom_str a))
                  [ ("port", factor); ("atom", atom_str a) ];
              (match List.assoc_opt a.pred !sigs with
               | Some s when List.length s <> List.length a.terms ->
                 emit "arity-mismatch"
                   (Printf.sprintf "weight %s: %s arity %d != declared %d"
                      factor a.pred (List.length a.terms) (List.length s))
                   [ ("pred", a.pred);
                     ("expected", string_of_int (List.length s));
                     ("got", string_of_int (List.length a.terms)) ]
               | _ -> ()))
            (pat.ratom :: pat.rguards);
          if not (known_pred pat.ratom.pred) then
            emit "reads-not-resource"
              (Printf.sprintf "weight %s: reads atom '%s' is not a \
                               declared resource predicate" factor
                 pat.ratom.pred)
              [ ("port", factor); ("pred", pat.ratom.pred) ];
          List.iter (fun (g : atom) ->
              if not (is_bwd g.pred) then
                emit "reads-guard-not-bwd"
                  (Printf.sprintf "weight %s: reads guard '%s' is not \
                                   declared bwd" factor g.pred)
                  [ ("port", factor); ("pred", g.pred) ])
            pat.rguards;
          let bound =
            formals
            @ List.concat_map (fun (g : atom) ->
                List.filter_map (function
                    | TVar v -> Some v | TConst _ -> None) g.terms)
              pat.rguards in
          List.iter (function
              | TVar v when not (List.mem v bound) ->
                emit "reads-var-unbound"
                  (Printf.sprintf "weight %s: reads var %s unbound (not \
                                   a formal, not guard-enumerated)"
                     factor v)
                  [ ("port", factor); ("var", v) ]
              | _ -> ())
            pat.ratom.terms)
        pats)
    !p_reads;

  (* sweep 2: entries (decl order); horn entries appended last *)
  let entries = ref [] and horn_entries = ref [] in
  let members = type_members (!types @ base_types) in
  (* every rule and link in source order, for the closure pass below:
     name, body atoms (bwd guards included, as metispy's), head, slice *)
  let clauses = ref [] in
  let p_weight_refs = ref [] in
  let horn_layer =
    match cat.clayers, base_layers with l :: _, _ | [], l :: _ -> l | [], [] -> "horn" in
  (* newest-first, reversed once into k_entries (O(1) per clause) *)
  let add_horn ?(src = Diag.no_src) payload =
    horn_entries :=
      { Catalog.e_name =
           (* "horn/<head atom>" as metispy names it (str(atom)):
              clauses of one predicate stay distinguishable *)
           (let (hp, ha) = payload.Catalog.h_head in
            "horn/" ^ (if ha = [] then hp
                       else hp ^ "(" ^ String.concat "," ha ^ ")"));
         e_layer = horn_layer; e_comment = "Horn clause.";
         e_payload = Catalog.PHorn payload; e_src = src } :: !horn_entries in
  (* an `X : t` premise names a declared type *)
  let type_atoms emit atoms =
    List.iter (fun (a : atom) ->
        if is_type_atom a.pred && not (List.mem_assoc a.pred !sigs) then
          let t = String.sub a.pred 1 (String.length a.pred - 1) in
          emit "type-unknown" (Printf.sprintf "%s: '%s' is not a type" (atom_str a) t)
            [ ("pred", atom_str a); ("type", t) ]) atoms in
  (* a static clause's variable takes the narrowest type of its positions;
     the solver knows no types, so where another position is wider the clause
     says it: `X : t` *)
  let narrowed head body =
    let atoms = head :: body in
    List.concat_map (fun (v, ty) ->
        let wider = List.exists (fun (a : atom) -> match List.assoc_opt a.pred !sigs with
            | Some s when List.length s = List.length a.terms ->
              List.exists2 (fun t sty -> t = TVar v && sty <> ty) a.terms s
            | _ -> false) atoms in
        let said = List.exists (fun (a : atom) -> a.pred = ":" ^ ty && a.terms = [ TVar v ]) body in
        if wider && not said then [ (":" ^ ty, [ v ]) ] else [])
      (infer_vars ~emit:(fun _ _ _ -> ()) "" atoms !sigs findings) in
  List.iter2 (fun d dloc -> match d with
      | DFact a ->
        let fsrc = src_of dloc ("fact/" ^ a.pred) "" (decl_line d) [a] in
        let emit = emitter fsrc in
        if not (List.mem a.pred !bwd) then
          emit "fact-not-bwd"
            (Printf.sprintf "fact %s: predicate not declared bwd"
               (atom_str a))
            [ ("pred", a.pred) ]
        else begin
          (* a var in a fact is universally quantified over the type
             its position declares (`plus(n0,N,N).` = Pi N:nat) — the
             Ceptre/Twelf reading of a bodiless clause; typed like a
             rule var (conflicting positions are a finding) *)
          ignore (infer_vars ~emit ~conflict_code:"fact-var-conflict"
                    ("fact " ^ atom_str a) [a] !sigs findings);
          check_consts ~emit ("fact " ^ atom_str a) [a] !sigs
            members findings;
          List.iter (fun (text, v, ty) ->
              emit "fact-var-singleton" text [ ("var", v); ("type", ty) ])
            (singleton_fact_vars a !sigs);
          let vs = List.sort_uniq compare
              (List.filter_map (function
                   | TVar v -> Some v | TConst _ -> None) a.terms) in
          add_horn ~src:fsrc
            { h_head = pattern a; h_body = narrowed a []; h_vars = vs }
        end
      | DHorn (h, body) ->
        let hsrc = src_of dloc ("horn/" ^ h.pred) "" (decl_line d)
            (h :: body) in
        check_consts ~emit:(emitter hsrc) ("horn " ^ atom_str h)
          (h :: body) !sigs members findings;
        let vs = List.sort_uniq compare
            (List.concat_map (fun (a : atom) ->
                 List.filter_map (function
                     | TVar v -> Some v | TConst _ -> None) a.terms)
               (h :: body)) in
        type_atoms (emitter hsrc) (h :: body);
        add_horn ~src:hsrc
          { h_head = pattern h; h_body = List.map pattern body @ narrowed h body;
            h_vars = vs }
      | DStage s ->
        List.iter (fun (r : rule) ->
            let body_atoms = List.filter_map (function
                | BAtom a -> Some a | BDistinct _ | BNot _ -> None) r.rbody in
            let atoms = body_atoms @ r.rhead in
            let rsrc = src_of r.rloc (s.sname ^ "/" ^ r.rname) r.rdoc
                (rule_line r)
                (List.filter (fun (a : atom) -> a.pred <> "one") atoms) in
            let emit = emitter rsrc in
            (* a `~p` the pairs did not rewrite (negate_pairs, above) *)
            List.iter (function
                | BNot a ->
                  (match negation_partner neg_ctx a with
                   | Error why ->
                     emit "negation-not-pair" why
                       [ ("rule", r.rname); ("pred", a.pred) ]
                   | Ok _ -> ())
                | _ -> ()) r.rbody;
            clauses := !clauses @ [ (r.rname, body_atoms, r.rhead, rsrc) ];
            if String.trim r.rdoc = "" then
              emit "doc-missing"
                (Printf.sprintf "%s: missing %%%% doc (mandatory)" r.rname)
                [ ("rule", r.rname) ];
            let vars = infer_vars ~emit r.rname atoms !sigs findings in
            check_consts ~emit r.rname atoms !sigs members
              findings;
            List.iter (fun (a : atom) ->
                List.iter (function
                    | TVar v when List.assoc_opt v vars = None ->
                      emit "var-untypable"
                        (Printf.sprintf "%s: var %s untypable" r.rname v)
                        [ ("var", v) ]
                    | _ -> ())
                  a.terms)
              atoms;
            (* range restriction: a right-side variable no left-side atom
               binds would be drawn over its whole type by the grounder
               (policy-tuning step 1: a brain's rule OOM-killed at 6G) *)
            type_atoms emit atoms;
            let bound = List.concat_map (fun (a : atom) ->
                if is_type_atom a.pred then [] else    (* a type binds nothing, as <> *)
                List.filter_map (function
                    | TVar v -> Some v | TConst _ -> None) a.terms)
                body_atoms in
            (* a distinct pair X <> t: X, and t when it is a variable, must be
               bound by a left-side atom (a pair binds nothing); a constant t
               must be a member of X's type. Else the pair would silently
               exclude nothing: a typo for a constant, or an unbound variable *)
            List.iter (function
                | BAtom _ | BNot _ -> ()
                | BDistinct (x, t) ->
                  let is_var v = v <> "" && v.[0] >= 'A' && v.[0] <= 'Z' in
                  List.iter (fun v ->
                      if is_var v && not (List.mem v bound) then
                        emit "var-untypable"
                          (Printf.sprintf "%s: var %s untypable" r.rname v)
                          [ ("var", v) ])
                    [x; t];
                  if not (is_var t) then
                    (match List.assoc_opt x vars with
                     | Some ty ->
                       (match Hashtbl.find_opt members ty with
                        | Some cs when not (Hashtbl.mem cs t) ->
                          emit "const-not-in-type"
                            (Printf.sprintf
                               "%s: constant '%s' is not a %s (<> argument 2)"
                               r.rname t ty)
                            [ ("const", t); ("type", ty); ("pred", "<>");
                              ("arg", "2") ]
                        | _ -> ())
                     | None -> ()))
              r.rbody;
            let free = List.fold_left (fun acc (a : atom) ->
                List.fold_left (fun acc t -> match t with
                    | TVar v when not (List.mem v bound)
                                  && not (List.mem v acc) -> acc @ [v]
                    | _ -> acc) acc a.terms)
                [] r.rhead in
            List.iter (fun v ->
                emit "rhs-var-unbound"
                  (Printf.sprintf
                     "%s: variable %s on the right side is bound nowhere \
                      on the left" r.rname v)
                  [ ("var", v) ])
              free;
            let consume = ref [] and persist = ref []
            and guards = ref [] in
            List.iter (function
                | BDistinct _ | BNot _ -> ()
                | BAtom a when is_type_atom a.pred -> ()  (* spent on the variable's type *)
                | BAtom a ->
                  if is_bwd a.pred then
                    guards := !guards @ [pattern a]
                  else if a.persist then
                    persist := !persist @ [pattern a]
                  else consume := !consume @ [pattern a])
              r.rbody;
            emit_guard_cycle emit r.rname
              (List.filter_map (function
                   | BAtom a when is_bwd a.pred -> Some a
                   | _ -> None) r.rbody);
            let weight = ref 1.0 in
            (match r.rweight with
             | None -> ()
             | Some (WVal v) -> weight := v
             | Some (WRef { factor; wargs; complement }) ->
               if List.assoc_opt factor !p_weights = None then
                 emit "weight-port-undeclared"
                   (Printf.sprintf "%s: weight port '%s' not declared"
                      r.rname factor)
                   [ ("port", factor) ];
               List.iter (function
                   | TVar v when List.assoc_opt v vars = None ->
                     emit "weight-arg-not-var"
                       (Printf.sprintf "%s: weight arg %s is not a rule var"
                          r.rname v)
                       [ ("port", factor); ("arg", v) ]
                   | _ -> ())
                 wargs;
               (match List.assoc_opt factor !p_reads,
                      List.assoc_opt factor !p_weights with
                | Some _, Some formals
                  when List.length wargs <> List.length formals ->
                  emit "arity-mismatch"
                    (Printf.sprintf "%s: weight %s takes %d args, got %d"
                       r.rname factor (List.length formals)
                       (List.length wargs))
                    [ ("pred", factor);
                      ("expected", string_of_int (List.length formals));
                      ("got", string_of_int (List.length wargs)) ]
                | _ -> ());
               p_weight_refs := !p_weight_refs @
                 [(r.rname,
                   { w_factor = factor;
                     w_args = List.map term_str wargs;
                     w_compl = complement })]);
            entries := !entries @
              [{ Catalog.e_name = r.rlayer ^ "/" ^ r.rname;
                 e_layer = r.rlayer; e_comment = r.rdoc;
                 e_src = rsrc;
                 e_payload = Catalog.PSchema {
                     cs_name = r.rname; cs_stage = s.sname;
                     cs_vars = vars;
                     cs_consume = !consume;
                     cs_produce = List.filter_map (fun (a : atom) ->
                         if a.pred = "one" then None    (* LL unit *)
                         else Some (pattern a)) r.rhead;
                     cs_persist = !persist;
                     cs_guards = !guards;
                     cs_distinct = List.filter_map (function
                         | BDistinct (a, b) -> Some (a, b)
                         | BAtom _ | BNot _ -> None) r.rbody;
                     cs_weight = !weight } }])
          s.srules
      | DLink l ->
        let atoms = l.lpre_atoms @ l.lpost_atoms in
        let lsrc = src_of dloc ("qui/" ^ l.lname) l.ldoc (decl_line d)
            atoms in
        let emit = emitter lsrc in
        clauses := !clauses @
          [ (l.lname, l.lpre_atoms, l.lpost_atoms,
             src_of dloc ("qui/" ^ l.lname) l.ldoc (decl_line d)
               (List.filter (fun (a : atom) -> a.pred <> "one") atoms)) ];
        if String.trim l.ldoc = "" then
          emit "doc-missing"
            (Printf.sprintf "%s: missing %%%% doc (mandatory)" l.lname)
            [ ("rule", l.lname) ];
        let vars = infer_vars ~emit l.lname atoms !sigs findings in
        check_consts ~emit l.lname atoms !sigs members
          findings;
        let consume = ref [] and persist = ref []
        and guards = ref [] in
        List.iter (fun (a : atom) ->
            if is_bwd a.pred then
              guards := !guards @ [pattern a]
            else if a.persist then persist := !persist @ [pattern a]
            else consume := !consume @ [pattern a])
          (List.filter (fun (a : atom) -> not (is_type_atom a.pred)) l.lpre_atoms);
        type_atoms emit atoms;
        emit_guard_cycle emit l.lname
          (List.filter (fun (a : atom) -> is_bwd a.pred) l.lpre_atoms);
        List.iter (fun (a : atom) ->
            if is_bwd a.pred then
              emit "link-post-bwd"
                (Printf.sprintf "%s: bwd '%s' in link post" l.lname a.pred)
                [ ("pred", a.pred) ])
          l.lpost_atoms;
        entries := !entries @
          [{ Catalog.e_name = l.llayer ^ "/" ^ l.lname;
             e_layer = l.llayer; e_comment = l.ldoc;
             e_src = lsrc;
             e_payload = Catalog.PLink {
                 ls_name = l.lname; ls_pre = l.lpre;
                 ls_post = l.lpost; ls_first = l.lfirst;
                 ls_weight = Option.value l.lweight ~default:1.0; ls_vars = vars;
                 ls_consume = !consume;
                 ls_produce = List.map pattern l.lpost_atoms;
                 ls_persist = !persist; ls_guards = !guards;
                 ls_distinct = [] } }]
      | _ -> ())
    cat.cdecls cat.cdecl_locs;

  (* the closure declarations (spec/00 §5a, CHECKS.md §4): in one pass,
     in this order (metispy compile_catalog mirrors it): a family's
     unknown member, an invariant's unknown member, then per rule and
     link in source order a family member written (family-produced) and
     a broken invariant sum (invariant-broken), then a family nobody
     reads. With a base, its families and invariants come first and the
     pack's rules are held to them (they carry no location). *)
  let own_families = List.filter_map (fun (d, l) -> match d with
      | DFamily (n, ms, ts) -> Some (n, ms, ts, l, d) | _ -> None) decl_locs in
  let families = (match base with
      | Some ((bcat : Catalog.t), _) ->
        List.map (fun (n, ms, ts) -> (n, ms, ts, Ast.no_loc, DFamily (n, ms, ts))) bcat.k_families
      | None -> [])
    @ own_families in
  let invariants = (match base with
      | Some ((bcat : Catalog.t), _) ->
        List.map (fun (n, ms, t, ts) -> (n, ms, t, ts, Ast.no_loc, DInvariant (n, ms, t, ts))) bcat.k_invariants
      | None -> [])
    @ List.filter_map (fun (d, l) -> match d with
        | DInvariant (n, ms, t, ts) -> Some (n, ms, t, ts, l, d) | _ -> None) decl_locs in
  (* a member unknown; for one over types (spec/00 §5a), a member declared
     over other types than the family's or the invariant's *)
  let members_known kind n ms ts l d =
    List.iter (fun m ->
        let src = decl_source vocab lay l (kind ^ "/" ^ n) d in
        if not (known_pred m) then
          emitter src (kind ^ "-member-unknown")
            (Printf.sprintf "%s %s: '%s' is not a declared state predicate" kind n m)
            [ (kind, n); ("member", m) ]
        else if ts <> [] then
          match List.assoc_opt m !sigs with
          | Some args when args <> ts ->
            emitter src (kind ^ "-member-signature")
              (Printf.sprintf "%s %s%s: '%s' is declared over (%s): one member per tuple needs \
                               each over the same types"
                 kind n (Ast.over_str ts) m (String.concat ", " args))
              [ (kind, n); ("member", m); ("types", String.concat ", " ts);
                ("declared", String.concat ", " args) ]
          | _ -> ()) ms in
  List.iter (fun (n, ms, ts, l, d) -> members_known "family" n ms ts l d) families;
  List.iter (fun (n, ms, _, ts, l, d) -> members_known "invariant" n ms ts l d) invariants;
  let read_by = Hashtbl.create 16 in
  let tuple (a : atom) =
    String.concat "," (List.map (function TVar v | TConst v -> v) a.terms) in
  List.iter (fun (name, (body : atom list), (head : atom list), src) ->
      let consumed = List.filter (fun (a : atom) -> not a.persist) body in
      let produced = List.filter (fun (a : atom) -> a.pred <> "one") head in
      List.iter (fun (a : atom) -> Hashtbl.replace read_by a.pred ()) body;
      let emit = emitter src in
      List.iter (fun (fname, ms, _, _, _) ->
          let hit = List.sort_uniq compare
              (List.filter (fun p -> List.mem p ms)
                 (List.map (fun (a : atom) -> a.pred) (consumed @ produced))) in
          if hit <> [] then
            emit "family-produced"
              (Printf.sprintf "%s: writes %s of family %s: a family is the host's, \
                               a rule only reads a member"
                 name (String.concat ", " hit) fname)
              [ ("rule", name); ("family", fname); ("members", String.concat " " hit) ])
        families;
      List.iter (fun (iname, ms, _, ts, _, _) ->
          let mine = List.filter (fun (a : atom) -> List.mem a.pred ms) in
          let count at l = List.length (List.filter (fun a -> at = None || at = Some (tuple a)) (mine l)) in
          if ts = [] then begin
            let delta = count None produced - count None consumed in
            if delta <> 0 then
              emit "invariant-broken"
                (Printf.sprintf "%s: moves the sum of invariant %s by %+d" name iname delta)
                [ ("rule", name); ("invariant", iname); ("delta", Printf.sprintf "%+d" delta) ]
          end else begin
            (* the sum per tuple: the members' atoms grouped by their arguments,
               as written; each group's delta 0 *)
            let at = List.fold_left (fun acc a ->
                let t = tuple a in if List.mem t acc then acc else acc @ [ t ])
                [] (mine consumed @ mine produced) in
            match List.find_map (fun t ->
                let d = count (Some t) produced - count (Some t) consumed in
                if d <> 0 then Some (t, d) else None) at with
            | Some (t, delta) ->
              emit "invariant-broken"
                (Printf.sprintf "%s: moves the sum of invariant %s at (%s) by %+d" name iname t delta)
                [ ("rule", name); ("invariant", iname); ("delta", Printf.sprintf "%+d" delta);
                  ("tuple", t) ]
            | None -> ()
          end)
        invariants)
    !clauses;
  (* family-unread: the unit's own families only; a pack is judged on its
     own rules, and the base's readers are not here to count *)
  List.iter (fun (n, ms, _, l, d) ->
      if not (List.exists (Hashtbl.mem read_by) ms) then
        emitter (decl_source vocab lay l ("family/" ^ n) d)
          "family-unread"
          (Printf.sprintf "family %s: no rule reads a member" n)
          [ ("family", n) ])
    own_families;

  if !findings <> [] then fail_now (List.rev !findings);

  let layers = if cat.clayers <> [] then cat.clayers
    else base_layers in
  let stages = if cat.cstages <> [] then cat.cstages
    else base_stages in
  let kcat = { Catalog.k_name = cat.cname; k_version = cat.cversion;
               k_layers = layers; k_stages = stages;
               k_types = !types @ List.map (fun (t, _) -> (t, [])) !abstract;
               k_tree = List.filter (fun (t, _) -> List.mem_assoc t !types) tree
                        @ List.map (fun (t, _) -> (t, (None, false, []))) !abstract;
               k_namespaces = !namespaces;
               k_preds = !preds; k_bwd = !bwd;
               k_sigs = List.filter (fun (n, _) -> List.mem_assoc n !preds || List.mem n !bwd) !sigs;
               k_entries = !entries @ List.rev !horn_entries;
               k_abstract = List.map fst !abstract;
               k_families = List.map (fun (n, ms, ts, _, _) -> (n, ms, ts)) families;
               k_invariants = List.map (fun (n, ms, t, ts, _, _) -> (n, ms, t, ts)) invariants;
               k_interfaces = interfaces;
               k_srcs = List.filter_map (fun (d, l) ->
                   let key = match d with
                     | DPred (n, _, _, _) -> Some ("pred/" ^ n)
                     | DBwd (n, _) -> Some ("bwd/" ^ n)
                     | DNamespace (n, _, _) -> Some ("namespace/" ^ n)
                     | DType (n, _, _) -> Some ("type/" ^ n)
                     | DInterface (n, _, _, _) -> Some ("interface/" ^ n)
                     | _ -> None in
                   Option.map (fun k ->
                       (k, decl_source vocab
                          (if cat.clayers <> [] then cat.clayers
                           else base_layers) l k d)) key)
                   decl_locs
                 @ List.map (fun (t, src) -> ("types/" ^ t, src))
                   abstract_src } in
  if cat.cextends = None then
    (match Catalog.typecheck kcat with
     | [] -> ()
     | fs -> fail_now fs);
  (kcat, { p_weights = !p_weights; p_reads = !p_reads;
           p_weight_refs = !p_weight_refs; p_guards = !p_guards;
           p_inputs = !p_inputs; p_outputs = !p_outputs })
