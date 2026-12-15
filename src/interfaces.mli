(* SPDX-License-Identifier: Apache-2.0 *)
(* `interface NAME (type) : p q.` (spec 21 §4): every type under `type`, and
   every constant declared in one, has a row of each static predicate named. *)

(* interface-incomplete and interface-many: a finding per type or constant and predicate without the rows asked for *)
val check : Catalog.t -> string list

(* the interfaces' own types that do not implement them themselves: no member
   arrives directly in one, only in a type under it *)
val bases : Catalog.t -> string list
