(* SPDX-License-Identifier: Apache-2.0 *)
(* Hand-rolled tokenizer for rulescript v2 (00-language-spec §1).
   Mirrors parser.py _TOKEN; no regex dependency — a certifier ships
   with zero deps. *)

type token =
  | Doc of string          (* %% line, trimmed *)
  | Str of string          (* "..." without quotes *)
  | Arrow                  (* -o *)
  | HornSep                (* :- *)
  | Ne                     (* <> *)
  | AtW                    (* @w *)
  | AtFirst                (* @first *)
  | AtMark of string       (* @NAME: a pred's mark *)
  | Range                  (* .. *)
  | Num of string
  | Ident of string
  | Punct of char          (* one of {}().,*:[]~$ *)

exception Lex_error of string

val tokens : string -> token list

val tokens_pos : string -> token list * (int * int) array
(* tokens plus each token's 1-based (line, col), for diagnostics *)

val line_col : string -> int -> int * int
(* 1-based (line, col) of a character offset *)
