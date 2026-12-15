(* SPDX-License-Identifier: Apache-2.0 *)
open Ast
open Lexer

exception Parse_error of string

let fail fmt = Printf.ksprintf (fun s -> raise (Parse_error s)) fmt

type st = { toks : token array; poss : (int * int) array;
            mutable i : int; mutable docs : string list;
            file : string }

let mk ?(file = "") (toks, poss) =
  { toks = Array.of_list toks; poss; i = 0; docs = []; file }

(* the location of the CURRENT token (a declared name, by convention) *)
let here p =
  if p.i < Array.length p.poss then
    let (line, col) = p.poss.(p.i) in { file = p.file; line; col }
  else { file = p.file; line = 0; col = 0 }

(* line:col of token index k (default: the token just consumed) *)
let where ?k p =
  let j = match k with Some k -> k | None -> p.i - 1 in
  if Array.length p.poss = 0 then "1:1"
  else
    let j = max 0 (min j (Array.length p.poss - 1)) in
    let (l, c) = p.poss.(j) in
    Printf.sprintf "%d:%d" l c

let peek ?(k = 0) p =
  if p.i + k < Array.length p.toks then Some p.toks.(p.i + k) else None

let next p =
  let t = peek p in p.i <- p.i + 1;
  match t with Some t -> t | None -> fail "unexpected end of input"

let expect_ident p = match next p with
  | Ident v -> v | _ -> fail "%s: expected identifier" (where p)

let expect_num p = match next p with
  | Num v -> v | _ -> fail "%s: expected number" (where p)

let expect_str p = match next p with
  | Str v -> v | _ -> fail "%s: expected string" (where p)

let punct p ch = match next p with
  | Punct c when c = ch -> ()
  | _ -> fail "%s: expected '%c'" (where p) ch

(* `hiding (a b)`'s names, after the keyword: a set, sorted, each once (spec/18 §3) *)
let hiding_names p =
  punct p '(';
  let rec go acc = match next p with
    | Ident v -> go (v :: acc)
    | Punct ')' -> List.sort_uniq compare acc
    | _ -> fail "%s: expected a rule name or ')' in hiding" (where p) in
  go []

let expect_kw p kw =
  let v = expect_ident p in
  if v <> kw then fail "expected %s, got %s" kw v

(* a pred's %% docs (metispy's PredDecl.doc, take_docs): kept beside the AST, by pred name, so they are never handed
   to the next rule (the sidecar's atom docs, its rules' lines) *)
let pred_docs : (string, string) Hashtbl.t = Hashtbl.create 64
let pred_doc name = Option.value (Hashtbl.find_opt pred_docs name) ~default:""

let take_docs p =
  let d = String.concat "\n" (List.rev p.docs) in p.docs <- []; d

let drain_docs p =
  let rec go () = match peek p with
    | Some (Doc d) -> p.i <- p.i + 1; p.docs <- d :: p.docs; go ()
    | _ -> () in
  go ()

(* range sugar: shared alpha prefix, inclusive int suffixes *)
let split_range_end s =
  let n = String.length s in
  let j = ref n in
  while !j > 0 && s.[!j - 1] >= '0' && s.[!j - 1] <= '9' do decr j done;
  if !j = n then None
  else Some (String.sub s 0 !j, int_of_string (String.sub s !j (n - !j)))

let expand_range a b =
  match split_range_end a, split_range_end b with
  | Some (pa, ia), Some (pb, ib) when pa = pb && ia <= ib ->
    List.init (ib - ia + 1) (fun k -> Printf.sprintf "%s%d" pa (ia + k))
  | _ -> fail "bad range %s..%s" a b

(* -- terms / atoms ---------------------------------------------------- *)

let is_upper s = s <> "" && s.[0] >= 'A' && s.[0] <= 'Z'

let term p = match next p with
  | Num v -> TConst v
  | Ident v -> if is_upper v then TVar v else TConst v
  | _ -> fail "%s: expected term" (where p)

let atom p =
  match peek p, peek ~k:1 p with
  | Some (Ident v), Some (Punct ':') when is_upper v ->
    ignore (next p); ignore (next p);
    { pred = ":" ^ expect_ident p; terms = [ TVar v ]; persist = false }
  | Some (Punct '~'), _ ->
    fail "%s: ~p is read only in a rule's premise (spec/00 §5b)" (where p)
  | _ ->
  let persist = (peek p = Some (Punct '$')) in
  if persist then ignore (next p);
  let name = expect_ident p in
  let terms =
    if peek p <> Some (Punct '(') then []
    else begin
      ignore (next p);
      let rec go acc =
        let t = term p in
        match next p with
        | Punct ')' -> List.rev (t :: acc)
        | Punct ',' -> go (t :: acc)
        | _ -> fail "%s: expected , or )" (where p) in
      go []
    end in
  { pred = name; terms; persist }

let body_elem p =
  match peek p, peek ~k:1 p with
  | Some (Ident v), Some Ne when is_upper v ->
    ignore (next p); ignore (next p);
    BDistinct (v, expect_ident p)
  | Some (Punct '~'), _ ->
    (* `~p`: the other member of p's declared pair, read (spec/00 §5b);
       already a read, so `~$p` is refused *)
    ignore (next p);
    if peek p = Some (Punct '$') then
      fail "%s: ~ reads the other member of a pair: write ~p, not ~$p" (where p);
    (match peek p, peek ~k:1 p with
     | Some (Ident v), Some (Punct ':') when is_upper v ->
       fail "%s: ~ takes a predicate's atom, not a type premise" (where p)
     | _ -> ());
    BNot (atom p)
  | _ -> BAtom (atom p)

let star_list p elem =
  let rec go acc =
    if peek p = Some (Punct '*') then begin
      ignore (next p); go (elem p :: acc)
    end else List.rev acc in
  go [elem p]

(* -- declarations ----------------------------------------------------- *)

let name_list_paren p =
  punct p '(';
  let rec go acc = match peek p with
    | Some (Punct ')') -> ignore (next p); List.rev acc
    | _ -> go (expect_ident p :: acc) in
  go []

let sig_args p =
  if peek p <> Some (Punct '(') then []
  else begin
    ignore (next p);
    let rec go acc =
      let v = expect_ident p in
      match next p with
      | Punct ')' -> List.rev (v :: acc)
      | Punct ',' -> go (v :: acc)
      | _ -> fail "%s: expected , or )" (where p) in
    go []
  end

let weight_expr p = match peek p with
  | Some (Num v) -> ignore (next p); WVal (float_of_string v)
  | _ ->
    let complement = (peek p = Some (Punct '~')) in
    if complement then ignore (next p);
    let factor = expect_ident p in
    let wargs =
      if peek p <> Some (Punct '(') then []
      else begin
        ignore (next p);
        let rec go acc = match peek p with
          | Some (Punct ')') -> ignore (next p); List.rev acc
          | _ ->
            let t = term p in
            if peek p = Some (Punct ',') then ignore (next p);
            go (t :: acc) in
        go []
      end in
    WRef { factor; wargs; complement }

let read_pattern p =
  let a = atom p in
  let rguards =
    if peek p = Some (Ident "if") then begin
      ignore (next p); star_list p atom
    end else [] in
  { ratom = a; rguards }

let reads_block p =
  punct p '{';
  let rec go acc = match peek p with
    | Some (Punct '}') -> ignore (next p); List.rev acc
    | _ ->
      let r = read_pattern p in
      if peek p = Some (Punct ',') then ignore (next p);
      go (r :: acc) in
  go []

let unit_atom = { pred = "one"; terms = []; persist = false }

(* a head position: '()' is the LL unit (alias of 'one'), else a
   '*'-list of atoms *)
let head_atoms p =
  if peek p = Some (Punct '(') && peek ~k:1 p = Some (Punct ')') then
    begin ignore (next p); ignore (next p); [unit_atom] end
  else star_list p atom

(* a rule parses to ONE OR MORE clauses: the alternative-head sugar
   '-o ( head @w w | head @w w ... )' expands here, in the parser,
   exactly as type-range sugar does — the AST, the compiled catalog
   and the canonical key see only the expanded clauses, named
   <name>-1 .. <name>-k. Sharing the body, the branches share the
   anchor token and form one CHOICE site: the weighted internal
   choice (the additive ⊕), with no kernel change. *)
let rule p =
  let rdoc = take_docs p in
  let rloc = here p in
  let rname = expect_ident p in
  punct p '['; let rlayer = expect_ident p in punct p ']';
  punct p ':';
  let rbody = star_list p body_elem in
  (match next p with Arrow -> () | _ -> fail "%s: expected -o" (where p));
  if peek p = Some (Punct '(')
     && peek ~k:1 p <> Some (Punct ')') then begin
    ignore (next p);
    let branch () =
      let h = head_atoms p in
      (match peek p with
       | Some AtW -> ignore (next p)
       | _ -> fail "alternative head: every branch needs '@w' \
                    (rule %s)" rname);
      (h, weight_expr p) in
    let rec go acc =
      let b = branch () in
      match next p with
      | Punct '|' -> go (b :: acc)
      | Punct ')' -> List.rev (b :: acc)
      | _ -> fail "%s: expected '|' or ')' in alternative head \
                   (rule %s)" (where p) rname in
    let branches = go [] in
    if List.length branches < 2 then
      fail "alternative head needs >= 2 branches (rule %s)" rname;
    punct p '.';
    List.mapi (fun k (rhead, w) ->
        { rname = Printf.sprintf "%s-%d" rname (k + 1);
          rlayer; rdoc; rbody; rhead; rweight = Some w; rloc })
      branches
  end else begin
    let rhead = head_atoms p in
    let rweight =
      if peek p = Some AtW then begin
        ignore (next p); Some (weight_expr p)
      end else None in
    punct p '.';
    [{ rname; rlayer; rdoc; rbody; rhead; rweight; rloc }]
  end

let stage_def p =
  let sname = expect_ident p in
  punct p '{';
  let rec go acc =
    drain_docs p;
    if peek p = Some (Punct '}') then begin
      ignore (next p); List.concat (List.rev acc)
    end else go (rule p :: acc) in
  let srules = go [] in
  let seen = Hashtbl.create 16 in
  List.iter (fun r ->
      if Hashtbl.mem seen r.rname then
        fail "duplicate rule name %s in stage %s \
              (note: alternative heads reserve <name>-<k>)"
          r.rname sname;
      Hashtbl.add seen r.rname ()) srules;
  { sname; srules }

let link_def p =
  let ldoc = take_docs p in
  let lname = expect_ident p in
  punct p '['; let llayer = expect_ident p in punct p ']';
  punct p ':';
  let lpre = expect_ident p in
  let lpre_atoms =
    if peek p = Some (Punct '*') then begin
      ignore (next p); star_list p atom
    end else [] in
  (match next p with Arrow -> () | _ ->
     fail "%s: expected -o" (where p));
  let lpost = expect_ident p in
  let lpost_atoms =
    if peek p = Some (Punct '*') then begin
      ignore (next p); star_list p atom
    end else [] in
  let lweight = if peek p <> Some AtW then None else begin
      ignore (next p);
      match weight_expr p with
      | WVal w -> Some w
      | WRef r -> fail "a link's '@w' is a number: '%s' is a port (link %s)" r.factor lname
    end in
  let lfirst = peek p = Some AtFirst in
  if lfirst then ignore (next p);
  punct p '.';
  { lname; llayer; ldoc; lpre; lpre_atoms; lpost; lpost_atoms; lweight; lfirst }

let type_consts p =
  punct p '{';
  let const_tok () = match next p with
    | Ident v | Num v -> v
    | _ -> fail "%s: bad type constant: a type is its finite set of constants, `type t {a b c}` or a range `{k0..k9}`; a constructor with arguments has no Metis form (Ceptre's `succ nat : nat` becomes a range and a bwd table over it)" (where p) in
  let rec go acc = match peek p with
    | Some (Punct '}') -> ignore (next p); List.rev acc
    | _ ->
      let v = const_tok () in
      if peek p = Some Range then begin
        ignore (next p);
        let v2 = const_tok () in
        go (List.rev_append (expand_range v v2) acc)
      end else go (v :: acc) in
  go []

let parse ?(file = "") text =
  let p = mk ~file (Lexer.tokens_pos text) in
  drain_docs p;
  expect_kw p "catalog";
  let cname = expect_ident p in
  let cversion = int_of_string (expect_num p) in
  punct p '.';
  let cprov = ref None and cextends = ref None in
  let clayers = ref [] and cstages = ref [] in
  let decls = ref [] in
  (* each decl is added with the loc of its declared name: keyword
     decls take it after the keyword (at := here p below), a bare
     atom at its head predicate *)
  let at = ref no_loc in
  let add d = decls := (d, !at) :: !decls in
  let rec loop () =
    drain_docs p;
    match peek p with
    | None -> ()
    | Some (Ident v) ->
      at := here p;
      let named () = ignore (next p); at := here p in
      (match v with
       | "include" -> named ();
         let path = expect_str p in
         let hiding = match peek p with
           | Some (Ident "hiding") -> ignore (next p); hiding_names p
           | _ -> [] in
         punct p '.'; add (DInclude (path, hiding))
       | "extends" -> ignore (next p);
         cextends := Some (expect_ident p); punct p '.'
       | "provenance" -> ignore (next p);
         let s = expect_ident p in
         let r = expect_str p in let d = expect_str p in
         punct p '.'; cprov := Some (s, r, d)
       | "layers" -> ignore (next p);
         clayers := name_list_paren p; punct p '.'
       | "stages" when peek ~k:1 p = Some (Punct '(') ->
         ignore (next p); cstages := name_list_paren p; punct p '.'
       | "types" when peek ~k:1 p = Some (Punct '(') ->
         (* abstract types (spec 12): the loc is the first declared
            name's token (A1), the '(' when the list is empty *)
         ignore (next p);
         (match peek ~k:1 p with
          | Some (Ident _) ->
            let (line, col) = p.poss.(p.i + 1) in
            at := { file = p.file; line; col }
          | _ -> at := here p);
         let names = name_list_paren p in
         punct p '.'; add (DTypes names)
       | "type" -> named ();
         let tname = expect_ident p in
         let parent = if peek p = Some (Punct '<') then begin
             ignore (next p); Some (expect_ident p) end else None in
         let consts = if peek p = Some (Ident "open") then [] else type_consts p in
         let opened = peek p = Some (Ident "open") in
         if opened then ignore (next p);
         punct p '.'; add (DType (tname, consts, { parent; opened }))
       | "namespace" -> named ();
         let nname = expect_ident p in
         expect_kw p "produce";
         let produce = name_list_paren p in
         let consume =
           if peek p = Some (Ident "consume") then begin
             ignore (next p); Some (name_list_paren p)
           end else None in
         punct p '.'; add (DNamespace (nname, produce, consume))
       | "pred" -> named ();
         let pname = expect_ident p in
         let args = sig_args p in
         punct p ':';
         let space = expect_ident p in
         (* its marks (spec 00 §pred): @NAME or @NAME(a, b), any number, carried to the sidecar for the host *)
         let rec marks acc = match peek p with
           | Some (AtMark m) ->
             if List.mem_assoc m acc then fail "%s: pred %s: the mark @%s twice (a mark is carried once)" (where p) pname m;
             ignore (next p); marks ((m, sig_args p) :: acc)
           | Some AtW | Some AtFirst ->
             fail "%s: pred %s: @w and @first are marks of a rule or a link, not of a pred" (where p) pname
           | _ -> List.rev acc in
         let marks = marks [] in
         punct p '.'; Hashtbl.replace pred_docs pname (take_docs p); add (DPred (pname, args, space, marks))
       | "bwd" -> named ();
         let bname = expect_ident p in
         let args = sig_args p in
         punct p '.'; add (DBwd (bname, args))
       | ("family" | "invariant")
         when (match peek ~k:1 p with Some (Ident _) -> true | _ -> false)
              && peek ~k:2 p = Some (Punct '(') ->
         (* the closure declarations (spec/00 §5a, CHECKS.md §4): `family
            NAME (p q r).` a host-published exclusive family; `invariant
            NAME (p q r) : N.` a linear P-invariant over the member's own
            atoms. Elsewhere `family` and `invariant` stay identifiers. *)
         named ();
         let cname = expect_ident p in
         (* `NAME(t, u) (p q)`: the first list, a second following, is the
            types it is over (one member per tuple), comma-separated as a
            pred's; else it is the members *)
         let first =
           punct p '(';
           let commas = ref false in
           let rec go acc = match peek p with
             | Some (Punct ')') -> ignore (next p); List.rev acc
             | Some (Punct ',') -> ignore (next p); commas := true; go acc
             | _ -> go (expect_ident p :: acc) in
           let l = go [] in (l, !commas) in
         let over, members =
           if peek p = Some (Punct '(') then begin
             if fst first = [] then fail "%s %s: over no types: write %s %s (p q)." v cname v cname;
             (fst first, name_list_paren p)
           end else begin
             if snd first then fail "%s %s: its members are space-separated: (p q)" v cname;
             ([], fst first)
           end in
         if members = [] then fail "%s %s: an empty member list" v cname;
         if v = "family" then begin
           punct p '.'; add (DFamily (cname, members, over))
         end else begin
           punct p ':';
           let total = expect_num p in
           if total = "" || not (String.for_all (fun c -> c >= '0' && c <= '9') total) then
             fail "invariant %s: the sum is a whole number of tokens, got '%s'" cname total;
           punct p '.'; add (DInvariant (cname, members, int_of_string total, over))
         end
       | "interface"
         when (match peek ~k:1 p with Some (Ident _) -> true | _ -> false)
              && peek ~k:2 p = Some (Punct '(') ->
         named ();
         let iname = expect_ident p in
         punct p '(';
         let ty = expect_ident p in
         punct p ')'; punct p ':';
         (* `one p`: exactly one row a member; `may p`: any number; a predicate may itself have either name *)
         let rec preds acc marks = match peek p with
           | Some (Ident ("one" | "may" as m)) when (match peek ~k:1 p with Some (Ident _) -> true | _ -> false) ->
             ignore (expect_ident p);
             let q = expect_ident p in preds (q :: acc) ((q, m) :: marks)
           | Some (Ident _) -> preds (expect_ident p :: acc) marks
           | _ -> (List.rev acc, List.rev marks) in
         let (ps, marks) = preds [] [] in
         if ps = [] then fail "interface %s: no predicate" iname;
         punct p '.'; add (DInterface (iname, ty, ps, marks))
       | "weight" | "guard" | "input" | "output" -> named ();
         let pkind = match v with
           | "weight" -> Weight | "guard" -> Guard
           | "input" -> Input | _ -> Output in
         let pname = expect_ident p in
         let pargs = sig_args p in
         let preads =
           if peek p = Some (Ident "reads") then begin
             if pkind <> Weight then
               fail "%s port %s: reads is for weight ports only" v
                 pname;
             ignore (next p); Some (reads_block p)
           end else None in
         punct p '.'; add (DPort { pkind; pname; pargs; preads })
       | "stage" -> named (); add (DStage (stage_def p))
       | "qui" -> named (); add (DLink (link_def p))
       | _ ->
         (* bare atom: Horn fact or rule *)
         let head = atom p in
         if peek p = Some HornSep then begin
           ignore (next p);
           let rec go acc =
             let b = atom p in
             if peek p = Some (Punct ',') then begin
               ignore (next p); go (b :: acc)
             end else List.rev (b :: acc) in
           let body = go [] in
           punct p '.'; add (DHorn (head, body))
         end else begin punct p '.'; add (DFact head) end);
      loop ()
    | Some _ -> fail "%s: expected declaration" (where ~k:p.i p) in
  loop ();
  { cname; cversion; cprov = !cprov; clayers = !clayers;
    cstages = !cstages; cextends = !cextends;
    cdecls = List.rev_map fst !decls;
    cdecl_locs = List.rev_map snd !decls }

let parse_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic; parse ~file:path s
