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
