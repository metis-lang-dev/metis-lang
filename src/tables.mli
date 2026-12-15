(* SPDX-License-Identifier: Apache-2.0 *)
(* The rows of the static predicates (spec 21 §2): every answer of each `bwd`
   predicate wanted, computed bottom-up from the facts. Each clause variable
   ranges over the constants all its positions' types share, so a recursive
   relation ends where its types do, whatever cycle it has. *)

val rows :
  clauses:Catalog.horn_clause list ->
  sigs:(string * string list) list ->
  members:(string -> string list) ->   (* a type's constants *)
  string list ->                       (* the predicates wanted *)
  (string * string list list) list     (* each with its rows, sorted *)

(* The same over a program whose open types have members yet to come: a cell `*t` is any run-time member of t, and
   `=i` the very one that stands at the row's position i (from 1). *)
val generic : Catalog.t -> string list -> (string * string list list) list
val star : string -> string
val same_cell : string -> bool
