(* SPDX-License-Identifier: Apache-2.0 *)
(* source position of a declaration — the DECLARED NAME's token
   (rule/link/type/pred/bwd name; a fact's or Horn rule's head
   predicate). Diagnostics only: never compiled, never keyed; the
   round-trip contract compares with locations stripped. *)
type loc = { file : string; line : int; col : int }

type term = TVar of string | TConst of string

type atom = { pred : string; terms : term list; persist : bool }

type body_elem = BAtom of atom | BDistinct of string * string
  | BNot of atom   (* `~p`: p one of a declared pair; read as `$q`, its partner (spec/00 §5b) *)

type weight =
  | WVal of float
  | WRef of { factor : string; wargs : term list; complement : bool }

type read_pattern = { ratom : atom; rguards : atom list }

type rule = {
  rname : string; rlayer : string; rdoc : string;
  rbody : body_elem list; rhead : atom list;
  rweight : weight option;
  rloc : loc }

type stage_d = { sname : string; srules : rule list }

type link_d = {
  lname : string; llayer : string; ldoc : string;
  lpre : string; lpre_atoms : atom list;
  lpost : string; lpost_atoms : atom list;
  lweight : float option;   (* `@w 3`: its odds against the links it is drawn with *)
  lfirst : bool }   (* `@first`: before the stage's other links *)

type port_kind = Weight | Guard | Input | Output

(* a type's place (spec 21): the type it is under, and whether members may
   arrive at run time (`type lamp < device {l1} open.`) *)
type kind = { parent : string option; opened : bool }

(* `X : lamp`, a premise on the variable's type, is an atom of this
   reserved static predicate: ":lamp"(X) *)
let is_type_atom p = p <> "" && p.[0] = ':'

type decl =
  | DInclude of string * string list   (* the unit, the rules hidden from it: sorted, each once (spec/18 §3) *)
  | DType of string * string list * kind
  | DTypes of string list      (* `types (a b).`: abstract type names (spec 12) *)
  | DNamespace of string * string list * string list option
  | DPred of string * string list * string * (string * string list) list   (* name, types, namespace, marks *)
  | DBwd of string * string list
  | DPort of { pkind : port_kind; pname : string;
               pargs : string list;
               preads : read_pattern list option }
  | DStage of stage_d
  | DLink of link_d
  | DFact of atom
  | DHorn of atom * atom list
  | DFamily of string * string list * string list
      (* ... and the types it is over: [] holds one member predicate overall; `family NAME(t, u) (p q).`
         one member per tuple of t x u, each member declared over exactly (t, u) (spec/00 §5a) *)
      (* `family NAME (p q r).`: a host-published exclusive family (spec/00 §5a) *)
  | DInvariant of string * string list * int * string list   (* ... and its types: the sum per tuple *)
      (* `invariant NAME (p q r) : N.`: a linear P-invariant over the members (spec/00 §5a) *)
  | DInterface of string * string * string list * (string * string) list   (* ... and the marks: p is `one`, or `may` *)
      (* `interface NAME (type) : p q.`: each type under `type` has rows of p and q (spec 21 §4) *)

type catalog = {
  cname : string; cversion : int;
  cprov : (string * string * string) option;
  clayers : string list; cstages : string list;
  cextends : string option;
  cdecls : decl list;
  cdecl_locs : loc list }   (* aligned 1:1 with cdecls *)

let no_loc = { file = ""; line = 0; col = 0 }

let strip_locs (c : catalog) =
  let strip_rule r = { r with rloc = no_loc } in
  { c with
    cdecl_locs = List.map (fun _ -> no_loc) c.cdecl_locs;
    cdecls = List.map (function
        | DStage s -> DStage { s with srules = List.map strip_rule s.srules }
        | d -> d) c.cdecls }

(* a rule's source name: alternative heads parse to <name>-<k> *)
let rule_base n =
  match String.rindex_opt n '-' with
  | Some i when i > 0 && i < String.length n - 1
                && String.for_all (fun c -> c >= '0' && c <= '9')
                     (String.sub n (i + 1) (String.length n - i - 1)) -> String.sub n 0 i
  | _ -> n

let term_str = function TVar v -> v | TConst v -> v

let atom_str a =
  if is_type_atom a.pred then
    Printf.sprintf "%s : %s" (String.concat "," (List.map term_str a.terms))
      (String.sub a.pred 1 (String.length a.pred - 1))
  else
  let base =
    if a.terms = [] then a.pred
    else Printf.sprintf "%s(%s)" a.pred
        (String.concat "," (List.map term_str a.terms)) in
  if a.persist then "$" ^ base else base

let weight_str = function
  | WVal v -> Printf.sprintf "@w %g" v
  | WRef { factor; wargs; complement } ->
    let args = if wargs = [] then ""
      else Printf.sprintf "(%s)"
          (String.concat "," (List.map term_str wargs)) in
    Printf.sprintf "@w %s%s%s"
      (if complement then "~" else "") factor args

let read_pattern_str p =
  if p.rguards = [] then atom_str p.ratom
  else Printf.sprintf "%s if %s" (atom_str p.ratom)
      (String.concat " * " (List.map atom_str p.rguards))

let doc_lines txt =
  if txt = "" then ""
  else String.concat ""
      (List.map (fun l -> "%% " ^ l ^ "\n")
         (String.split_on_char '\n' txt))

let atoms_str atoms = String.concat " * " (List.map atom_str atoms)

let body_str body =
  String.concat " * "
    (List.map (function
         | BAtom a -> atom_str a
         | BDistinct (a, b) -> a ^ " <> " ^ b
         | BNot a -> "~" ^ atom_str a) body)

(* one clause, canonical, no doc and no indent (a stage line of
   pretty; the diagnostic SUBJECT of a rule) *)
let rule_line r =
  let w = match r.rweight with
    | None -> "" | Some w -> "  " ^ weight_str w in
  (* the LL unit head prints as '()' (P4 sugar; the parser reads both
     spellings onto the same AST) *)
  let head = match r.rhead with
    | [{ pred = "one"; terms = []; persist = false }] -> "()"
    | hs -> atoms_str hs in
  Printf.sprintf "%s [%s] : %s -o %s%s." r.rname r.rlayer
    (body_str r.rbody) head w

(* one top-level declaration on one canonical line, no doc (stages are
   multi-line: use rule_line per clause) *)
let hiding_str = function
  | [] -> ""
  | names -> Printf.sprintf " hiding (%s)" (String.concat " " names)

(* a pred's marks as written: " @kept @ends(pursuing)" ("" none) *)
let marks_text marks =
  String.concat "" (List.map (fun (m, args) ->
      if args = [] then " @" ^ m else Printf.sprintf " @%s(%s)" m (String.concat "," args)) marks)

(* a family's or an invariant's types, as a pred's: "(job, place)", or "" *)
let over_str = function
  | [] -> ""
  | ts -> "(" ^ String.concat ", " ts ^ ")"

let decl_line = function
  | DInclude (p, h) -> Printf.sprintf "include \"%s\"%s." p (hiding_str h)
  | DType (n, cs, k) ->
    Printf.sprintf "type %s%s%s%s." n
      (match k.parent with Some p -> " < " ^ p | None -> "")
      (if cs = [] && k.opened then "" else Printf.sprintf " {%s}" (String.concat " " cs))
      (if k.opened then " open" else "")
  | DTypes ns -> Printf.sprintf "types (%s)." (String.concat " " ns)
  | DNamespace (n, prod, cons) ->
    let c' = match cons with
      | None -> ""
      | Some cs -> Printf.sprintf " consume (%s)" (String.concat " " cs) in
    Printf.sprintf "namespace %s produce (%s)%s." n
      (String.concat " " prod) c'
  | DPred (n, args, sp, marks) ->
    let a = if args = [] then ""
      else Printf.sprintf "(%s)" (String.concat "," args) in
    Printf.sprintf "pred %s%s : %s%s." n a sp (marks_text marks)
  | DBwd (n, args) ->
    let a = if args = [] then ""
      else Printf.sprintf "(%s)" (String.concat "," args) in
    Printf.sprintf "bwd %s%s." n a
  | DPort { pkind; pname; pargs; preads } ->
    let k = match pkind with
      | Weight -> "weight" | Guard -> "guard"
      | Input -> "input" | Output -> "output" in
    let a = if pargs = [] then ""
      else Printf.sprintf "(%s)" (String.concat "," pargs) in
    let r = match preads with
      | None -> ""
      | Some ps ->
        Printf.sprintf " reads {%s}"
          (String.concat ", " (List.map read_pattern_str ps)) in
    Printf.sprintf "%s %s%s%s." k pname a r
  | DFact a -> atom_str a ^ "."
  | DHorn (h, body) ->
    Printf.sprintf "%s :- %s." (atom_str h)
      (String.concat ", " (List.map atom_str body))
  | DFamily (n, ms, ts) ->
    Printf.sprintf "family %s%s (%s)." n (over_str ts) (String.concat " " ms)
  | DInvariant (n, ms, total, ts) ->
    Printf.sprintf "invariant %s%s (%s) : %d." n (over_str ts) (String.concat " " ms) total
  | DInterface (n, t, ps, marks) ->
    Printf.sprintf "interface %s (%s) : %s." n t
      (String.concat " " (List.map (fun p -> match List.assoc_opt p marks with
           | Some m -> m ^ " " ^ p | None -> p) ps))
  | DLink l ->
    let pre = if l.lpre_atoms = [] then l.lpre
      else l.lpre ^ " * " ^ atoms_str l.lpre_atoms in
    let post = if l.lpost_atoms = [] then l.lpost
      else l.lpost ^ " * " ^ atoms_str l.lpost_atoms in
    Printf.sprintf "qui %s [%s] : %s -o %s%s%s." l.lname l.llayer pre post
      (match l.lweight with Some w -> Printf.sprintf " @w %g" w | None -> "")
      (if l.lfirst then " @first" else "")
  | DStage s -> invalid_arg ("decl_line: stage " ^ s.sname)

let pretty (c : catalog) =
  let buf = Buffer.create 1024 in
  let line s = Buffer.add_string buf s; Buffer.add_char buf '\n' in
  line (Printf.sprintf "catalog %s %d." c.cname c.cversion);
  (match c.cextends with
   | Some e -> line (Printf.sprintf "extends %s." e) | None -> ());
  (match c.cprov with
   | Some (s, r, d) ->
     line (Printf.sprintf "provenance %s \"%s\" \"%s\"." s r d)
   | None -> ());
  if c.clayers <> [] then
    line (Printf.sprintf "layers (%s)." (String.concat " " c.clayers));
  if c.cstages <> [] then
    line (Printf.sprintf "stages (%s)." (String.concat " " c.cstages));
  List.iter (fun d -> match d with
      | DStage s ->
        line (Printf.sprintf "stage %s {" s.sname);
        List.iter (fun r ->
            Buffer.add_string buf (doc_lines r.rdoc);
            line ("  " ^ rule_line r))
          s.srules;
        line "}"
      | DLink l ->
        Buffer.add_string buf (doc_lines l.ldoc);
        line (decl_line d)
      | d -> line (decl_line d))
    c.cdecls;
  Buffer.contents buf

