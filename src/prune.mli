(* SPDX-License-Identifier: Apache-2.0 *)
(* the prune: a member no input gives, and no event that can fire names, is dropped (spec 21 §11) *)

(* TYPE -> the members given: of TYPE's members, only these come from outside. A type not listed is given whole *)
type given = (string * string list) list

(* the given members of the composition being linked: set by the link, read where each member is compiled *)
val current : given ref

(* (the catalog without the dropped members and the rows that name them, the dropped members). The events of the
   returned catalog are exactly the events of the given one that can fire; a catalog where that cannot be so (a row of
   a dropped member supports a row of a kept one) is returned unchanged, with a warning *)
val prune : given:given -> Catalog.t -> (string * int) list -> Catalog.t * string list

(* every cell of the rows files (metisc --rows, spec 21 §4): what they give, of any type *)
val given_of_rows : string list -> string list
