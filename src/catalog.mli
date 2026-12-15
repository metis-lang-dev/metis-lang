(* SPDX-License-Identifier: Apache-2.0 *)
(* Kernel catalog types + containment typecheck (00-language-spec §6).
   Mirrors metis/kernel/{schema,catalog,typing}.py. All assoc lists
   are INSERTION-ORDERED — order is semantic (01-ir-spec §0). *)

type pattern = string * string list

type clause_schema = {
  cs_name : string; cs_stage : string;
  cs_vars : (string * string) list;          (* var -> type, ordered *)
  cs_consume : pattern list; cs_produce : pattern list;
  cs_persist : pattern list; cs_guards : pattern list;
  cs_distinct : (string * string) list;
  cs_weight : float }

type link_schema = {
  ls_name : string; ls_pre : string; ls_post : string;
  ls_weight : float;
  ls_first : bool;
  ls_vars : (string * string) list;
  ls_consume : pattern list; ls_produce : pattern list;
  ls_persist : pattern list; ls_guards : pattern list;
  ls_distinct : (string * string) list }

type horn_clause = {
  h_head : pattern; h_body : pattern list; h_vars : string list }

type payload =
  | PSchema of clause_schema
  | PLink of link_schema
  | PHorn of horn_clause

type entry = {
  e_name : string; e_layer : string; e_comment : string;
  e_payload : payload;
  e_src : Diag.src }   (* the decl's diagnostic slice (spec 08) *)

type t = {
  k_name : string; k_version : int;
  k_layers : string list; k_stages : string list;
  k_types : (string * string list) list;     (* name -> every member, its subtypes' too *)
  k_tree : (string * (string option * bool * string list)) list;
    (* name -> the type it is under, open?, the constants declared in it (spec 21) *)     (* declaration order *)
  k_namespaces : (string * (string list * string list)) list;
  k_preds : (string * string) list;          (* pred -> namespace *)
  k_bwd : string list;
  k_sigs : (string * string list) list;      (* pred or bwd -> its argument types (the rule wire's tables) *)
  k_entries : entry list;
  k_abstract : string list;   (* abstract types left abstract (spec 12) *)
  k_families : (string * string list * string list) list;   (* name, members, the types it is over ([]: overall) *)
  k_invariants : (string * string list * int * string list) list;
  k_interfaces : (string * string * string list * (string * string) list) list;   (* name, type, static predicates (spec 21 §4) *)
    (* the closure declarations (spec/00 §5a), the base's first: not in the
       canonical key, not on the wire; a pack's rules are checked against them *)
  k_srcs : (string * Diag.src) list }
  (* decl slices for catalog-level / admission diagnostics (spec 08),
     keyed "pred/x", "bwd/x", "namespace/y", "type/t", "types/t" *)

(* the type tree (spec 21): a type's members with its subtypes' (`own` may add
   to each type's declared constants), whether one type is under another, and
   whether members may still arrive in it *)
type tree = (string * (string option * bool * string list)) list
val members : ?own:(string -> string list -> string list) -> tree -> string -> string list
val under : tree -> string -> string -> bool
val is_open : tree -> string -> bool

(* where a signature takes a member of the type: its first argument on the
   type's own line of the tree *)
val position : tree -> string -> string list -> int option

(* the static clauses, with a fact `:t(c)` per member of each type an
   `X : t` premise names *)
val static_world : ?own:(string -> string list -> string list) -> t -> horn_clause list

(* type-open: one finding per open type, what grounding refuses with; and the
   program over stated members, every type closed *)
val opened : t -> string list
val with_members : t -> (string * string list) list -> t

(* what a program starts with (spec 21 §3): an `#init` atom with a variable
   counts for each member of the variable's type; an atom named outright
   keeps its own count *)
val start : t -> (string * int) list -> (string * int) list

(* the first atom over a name nobody declared where members arrive: atom, name, type *)
val unknown_member : t -> (string * int) list -> (string * string * string) option

(* those whose type takes members at run time: what one that arrives brings *)
val brought : t -> (string * int) list -> (string * int) list

val emit : string list ref -> string -> string -> Diag.src -> (string * string) list -> unit
val src_of : t -> string -> Diag.src

val typecheck : t -> string list             (* findings; [] = OK *)

(* type-incomplete (spec 12): one finding per type left abstract, in
   declaration order — what grounding refuses with *)
val incomplete : t -> string list

exception Catalog_error of string list

(* containment by construction: a pack may only ADD — new types,
   namespaces, preds in ITS OWN namespaces, bwd, entries; never
   redeclare or extend, never claim a base namespace, never add a
   stage. Merged catalog is re-typechecked. *)
val admit : t -> t -> t
