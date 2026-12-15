(* SPDX-License-Identifier: Apache-2.0 *)
(* The rule wire (spec 21): a program as it was written, for a runtime that
   matches rules against the state (runtime/include/metis/rules.hpp). The
   types, each guard predicate's table of rows, and one record per rule:
   nothing is expanded over the rules' variables. The ground wire (wire.mli)
   of the same program holds the same events, one line each. *)

val lines : Catalog.t -> Compile.ports -> (string * int) list -> int -> string list

(* `metisc --rows P`: what a program says under its interfaces, with no rule of it: each interface, the types under its
   type, and the rows of its predicates. A host reads a plugin's port by them (spec 21 §4) *)
val rows : Catalog.t -> string list

(* a wire's file in a bundle: rules.wire, or ground.wire *)
val file : string list -> string

(* the program key at the init, no member arrived (spec 21 §6): the runtime's
   metis_rt_program_key of the same wire *)
val key : string list -> stage:string -> (string * int) list -> string
