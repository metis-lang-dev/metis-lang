(* SPDX-License-Identifier: Apache-2.0 *)
open Catalog

let rows ~clauses ~sigs ~members wanted =
  (* only what the wanted predicates rest on *)
  let rec closure seen = function
    | [] -> seen
    | p :: rest when List.mem p seen -> closure seen rest
    | p :: rest ->
      closure (p :: seen)
        (List.concat_map (fun c ->
             if fst c.h_head = p then List.map fst c.h_body else []) clauses @ rest) in
  let needed = closure [] wanted in
  let clauses = List.filter (fun c -> List.mem (fst c.h_head) needed) clauses in

  let sets = Hashtbl.create 16 in
  let set_of ty = match Hashtbl.find_opt sets ty with
    | Some s -> s
    | None ->
      let s = Hashtbl.create 64 in
      List.iter (fun c -> Hashtbl.replace s c ()) (members ty);
      Hashtbl.replace sets ty s; s in
  (* a clause with its variables' domains: the first position's type, kept to
     the constants every other position's type has *)
  let typed c =
    let positions = List.concat_map (fun (p, args) -> List.combine args (List.assoc p sigs))
        (c.h_head :: c.h_body) in
    let domain v = match List.filter (fun (a, _) -> a = v) positions with
      | [] -> []
      | (_, ty) :: more ->
        List.filter (fun k -> List.for_all (fun (_, t) -> Hashtbl.mem (set_of t) k) more)
          (members ty) in
    let dom = List.map (fun v ->
        let l = domain v in
        let s = Hashtbl.create 64 in
        List.iter (fun k -> Hashtbl.replace s k ()) l;
        (v, (l, s))) c.h_vars in
    (c, dom) in
  let clauses = List.map typed clauses in

  let known = Hashtbl.create 1024 in                (* (pred, row) *)
  let index = Hashtbl.create 1024 in                (* (pred, position, constant) -> rows *)
  let all = Hashtbl.create 64 in                    (* pred -> rows *)
  let found k tbl = Option.value ~default:[] (Hashtbl.find_opt tbl k) in
  let fresh = Queue.create () in
  let add p row =
    if not (Hashtbl.mem known (p, row)) then begin
      Hashtbl.replace known (p, row) ();
      Hashtbl.replace all p (row :: found p all);
      List.iteri (fun i c ->
          Hashtbl.replace index (p, i, c) (row :: found (p, i, c) index)) row;
      Queue.add (p, row) fresh
    end in
  let value s a = match List.assoc_opt a s with Some c -> c | None -> a in
  let unify dom s args row =
    let rec go s = function
      | [], [] -> Some s
      | a :: args, c :: row ->
        (match List.assoc_opt a dom with
         | None -> if a = c then go s (args, row) else None
         | Some (_, set) ->
           (match List.assoc_opt a s with
            | Some c0 -> if c0 = c then go s (args, row) else None
            | None -> if Hashtbl.mem set c then go ((a, c) :: s) (args, row) else None))
      | _ -> None in
    go s (args, row) in
  (* the known rows that can match: the smallest bucket of a bound position *)
  let matching dom s (p, args) =
    let best = ref None in
    List.iteri (fun i a ->
        let bound = not (List.mem_assoc a dom) || List.mem_assoc a s in
        if bound then begin
          let b = found (p, i, value s a) index in
          match !best with
          | Some b0 when List.compare_lengths b0 b <= 0 -> ()
          | _ -> best := Some b
        end) args;
    match !best with Some b -> b | None -> found p all in
  let rec join (c, dom) s = function
    | atom :: rest ->
      List.iter (fun row -> match unify dom s (snd atom) row with
          | Some s -> join (c, dom) s rest
          | None -> ()) (matching dom s atom)
    | [] ->
      (* a head variable the body leaves open: for every one of its type *)
      let (p, args) = c.h_head in
      let rec fill s = function
        | [] -> add p (List.map (value s) args)
        | a :: rest when List.mem_assoc a dom && not (List.mem_assoc a s) ->
          List.iter (fun k -> fill ((a, k) :: s) rest) (fst (List.assoc a dom))
        | _ :: rest -> fill s rest in
      fill s args in
  List.iter (fun (c, dom) -> if c.h_body = [] then join (c, dom) [] []) clauses;
  (* each new row, at every body position it can stand in *)
  while not (Queue.is_empty fresh) do
    let (p, row) = Queue.pop fresh in
    List.iter (fun (c, dom) ->
        List.iteri (fun i (q, args) ->
            if q = p then match unify dom [] args row with
              | Some s -> join (c, dom) s (List.filteri (fun j _ -> j <> i) c.h_body)
              | None -> ()) c.h_body) clauses
  done;
  List.map (fun p -> (p, List.sort compare (found p all))) wanted

let star t = "*" ^ t

let same_cell c = c <> "" && c.[0] = '='

(* A static clause can say of a run-time member its type, and that two positions hold the same one; never that two
   differ. So what holds of two members holds of one put in both places, and a row over members to come is a pattern:
   `*t` a member of t, `=i` the one at position i. As many members of a type as one row can hold tell every pattern
   apart. They are named `*t`, `*t 2`, `*t 3`...; a name of the program has no space. *)
let generic (cat : Catalog.t) wanted =
  let tree = cat.k_tree in
  let opened t = match List.assoc_opt t tree with Some (_, o, _) -> o | None -> false in
  let sigs = cat.k_sigs @ List.map (fun (t, _) -> (":" ^ t, [ t ])) cat.k_types in
  let twice (p, args) =
    let rec go = function
      | [] -> false
      | (a, t) :: rest -> Catalog.is_open tree t && List.mem_assoc a rest || go rest in
    go (List.filter (fun (a, _) -> a <> "" && a.[0] >= 'A' && a.[0] <= 'Z')
          (List.combine args (List.assoc p sigs))) in
  (* with no head that names a member twice, no row says it, and one of each type is enough *)
  let some_same = List.exists (fun e -> match e.e_payload with
      | PHorn h -> twice h.h_head | _ -> false) cat.k_entries in
  let places t = if not some_same then 1 else
      List.fold_left (fun n p ->
          max n (List.length (List.filter (fun at -> under tree t at) (List.assoc p sigs)))) 1 wanted in
  let own t cs = if not (opened t) then cs else
      cs @ List.init (places t) (fun i -> if i = 0 then star t else Printf.sprintf "%s %d" (star t) (i + 1)) in
  let pattern row =
    let rec go i seen = function
      | [] -> []
      | c :: rest when c <> "" && c.[0] = '*' ->
        (match List.assoc_opt c seen with
         | Some j -> Printf.sprintf "=%d" j :: go (i + 1) seen rest
         | None -> List.hd (String.split_on_char ' ' c) :: go (i + 1) ((c, i) :: seen) rest)
      | c :: rest -> c :: go (i + 1) seen rest in
    go 1 [] row in
  (* a pattern that only says of two places what a wider one leaves open is part of it *)
  let holder row = let a = Array.of_list row in
    Array.mapi (fun i c -> if same_cell c then int_of_string (String.sub c 1 (String.length c - 1)) - 1 else i) a in
  let within narrow wide =
    let n = holder narrow and w = holder wide and nc = Array.of_list narrow and wc = Array.of_list wide in
    let ok = ref (narrow <> wide) in
    Array.iteri (fun i _ ->
        if nc.(n.(i)) <> wc.(w.(i)) || n.(i) <> n.(w.(i)) then ok := false) nc;
    !ok in
  let widest rows =
    let by = Hashtbl.create 64 in                  (* only rows alike but for who is the same can hold each other *)
    let shape row = let h = holder row and a = Array.of_list row in Array.to_list (Array.map (fun j -> a.(j)) h) in
    List.iter (fun r -> Hashtbl.add by (shape r) r) rows;
    List.filter (fun r -> not (List.exists (within r) (Hashtbl.find_all by (shape r)))) rows in
  List.map (fun (p, rs) ->
      (p, if not some_same then rs else widest (List.sort_uniq compare (List.map pattern rs))))
    (rows ~clauses:(static_world ~own cat) ~sigs ~members:(members ~own tree) wanted)
