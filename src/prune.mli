(* SPDX-License-Identifier: Apache-2.0 *)
(* the prune: a member no input gives, and no event that can fire names, is dropped (spec 21 §11) *)

(* TYPE -> the members given: of TYPE's members, only these come from outside. A type not listed is given whole *)
type given = (string * string list) list

(* the given members of the composition being linked: set by the link, read where each member is compiled *)
val current : given ref

(* (the catalog without the dropped members and the rows that name them, the dropped members). Every event of the
   given catalog that can fire is an event of the returned one. A member whose row an event that can fire needs is
   kept, with a warning naming it and the row; where all are dropped, the returned catalog's events are exactly those
   that can fire *)
val prune : given:given -> Catalog.t -> (string * int) list -> Catalog.t * string list

(* every cell of the rows files (metisc --rows, spec 21 §4): what they give, of any type *)
val given_of_rows : string list -> string list
