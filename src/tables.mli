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
