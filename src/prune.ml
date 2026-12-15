(* SPDX-License-Identifier: Apache-2.0 *)
(* The prune (spec 21 §11; cross-concerns s-bc9a6dee, ha-alignment slice 0).

   A closed type may hold members that nothing outside ever gives: her classes for kinds of device no plugin has. Every
   predicate stays an input, so the host may tell any atom, but an atom over a member that is not given holds only
   when an event that can fire makes it. An event that needs such an atom, and no such event makes it, can never fire.
   A member that no event that can fire names (in an atom or in its substitution) is dropped with every Horn row that
   names it, and the program is grounded again: its events are those that can fire, and its key and sidecar are those
   of a program written without the member. A member that a rule or link names in its text is never dropped. *)

type given = (string * string list) list

let current : given ref = ref []

let consts a = match String.index_opt a '(' with
  | None -> []
  | Some i -> List.map String.trim (String.split_on_char ',' (String.sub a (i + 1) (String.length a - i - 2)))

let is_var x = x = "" || (x.[0] >= 'A' && x.[0] <= 'Z') || x.[0] = '_'
let pattern_consts (_, args) = List.filter (fun x -> not (is_var x)) args

let in_rules (cat : Catalog.t) =
  List.concat_map (fun (e : Catalog.entry) -> match e.Catalog.e_payload with
      | Catalog.PSchema s -> Catalog.(
        List.concat_map pattern_consts (s.cs_consume @ s.cs_produce @ s.cs_persist @ s.cs_guards)
        @ List.filter (fun x -> not (is_var x)) (List.concat_map (fun (x, y) -> [x; y]) s.cs_distinct))
      | Catalog.PLink l -> Catalog.(
        List.concat_map pattern_consts (l.ls_consume @ l.ls_produce @ l.ls_persist @ l.ls_guards)
        @ List.filter (fun x -> not (is_var x)) (List.concat_map (fun (x, y) -> [x; y]) l.ls_distinct))
      | Catalog.PHorn _ -> []) cat.Catalog.k_entries

let drop dead (cat : Catalog.t) =
  let bad c = Hashtbl.mem dead c in
  let pat_bad (_, args) = List.exists bad args in
  { cat with
    Catalog.k_types = List.map (fun (t, ms) -> (t, List.filter (fun m -> not (bad m)) ms)) cat.Catalog.k_types;
    k_tree = List.map (fun (t, (p, o, cs)) -> (t, (p, o, List.filter (fun c -> not (bad c)) cs))) cat.Catalog.k_tree;
    k_entries = List.filter (fun (e : Catalog.entry) -> match e.Catalog.e_payload with
        | Catalog.PHorn h -> not (pat_bad h.Catalog.h_head || List.exists pat_bad h.Catalog.h_body)
        | _ -> true) cat.Catalog.k_entries }

let names (p : Ground.program) = List.map (fun (e : Ground.event) -> e.Ground.ev_name) (Ground.events p)

let prune ~given (cat : Catalog.t) init =
  let named = Hashtbl.create 64 in
  List.iter (fun c -> Hashtbl.replace named c ()) (in_rules cat);
  let cands = Hashtbl.create 64 in
  List.iter (fun (t, gs) -> match List.assoc_opt t cat.Catalog.k_types with
      | None -> ()      (* a member that has no such type gives nothing to prune *)
      | Some ms -> List.iter (fun m -> if not (List.mem m gs) && not (Hashtbl.mem named m) then
                                 Hashtbl.replace cands m ()) ms) given;
  if Hashtbl.length cands = 0 then (cat, []) else begin
    let prog = Ground.ground cat init in
    let evs = Array.of_list (Ground.events prog) in
    let over a = List.exists (Hashtbl.mem cands) (consts a) in
    (* an atom over a member not given holds if the start has it, or an event that can fire makes it *)
    let holds = Hashtbl.create 1024 in
    List.iter (fun (a, n) -> if n > 0 && over a then Hashtbl.replace holds a ()) init;
    let waiting = Hashtbl.create 1024 in      (* atom -> the events that need it *)
    let need = Array.make (Array.length evs) 0 in
    let live = Array.make (Array.length evs) false in
    let queue = Queue.create () in
    Array.iteri (fun i (e : Ground.event) ->
        let atoms = List.sort_uniq compare
            (List.filter (fun a -> over a && not (Hashtbl.mem holds a)) (List.map fst (e.Ground.ev_consume @ e.Ground.ev_persist))) in
        need.(i) <- List.length atoms;
        List.iter (fun a -> Hashtbl.replace waiting a (i :: (try Hashtbl.find waiting a with Not_found -> []))) atoms;
        if atoms = [] then Queue.add i queue) evs;
    let make a = if over a && not (Hashtbl.mem holds a) then begin
        Hashtbl.replace holds a ();
        List.iter (fun j -> need.(j) <- need.(j) - 1; if need.(j) = 0 then Queue.add j queue)
          (try Hashtbl.find waiting a with Not_found -> [])
      end in
    while not (Queue.is_empty queue) do
      let i = Queue.pop queue in
      if not live.(i) then begin
        live.(i) <- true;
        List.iter (fun (a, _) -> make a) evs.(i).Ground.ev_produce
      end
    done;
    (* a member an event that can fire names, or the start holds, stays *)
    let kept = Hashtbl.create 64 in
    let keep c = if Hashtbl.mem cands c then Hashtbl.replace kept c () in
    List.iter (fun (a, _) -> List.iter keep (consts a)) init;
    Array.iteri (fun i (e : Ground.event) -> if live.(i) then begin
          List.iter (fun (a, _) -> List.iter keep (consts a)) (e.Ground.ev_consume @ e.Ground.ev_produce @ e.Ground.ev_persist);
          List.iter (fun (_, v) -> keep v) (Ports.tag_subst e.Ground.ev_name)
        end) evs;
    let dead = Hashtbl.create 64 in
    Hashtbl.iter (fun c () -> if not (Hashtbl.mem kept c) then Hashtbl.replace dead c ()) cands;
    if Hashtbl.length dead = 0 then (cat, []) else begin
      let cat' = drop dead cat in
      let want = List.filteri (fun i _ -> live.(i)) (Array.to_list (Array.map (fun (e : Ground.event) -> e.Ground.ev_name) evs)) in
      let gone = List.filter (fun c -> Hashtbl.mem dead c)
          (List.concat_map snd (List.filter (fun (t, _) -> List.mem_assoc t given) cat.Catalog.k_types)) in
      let gone = List.sort_uniq compare gone in
      if names (Ground.ground cat' init) = want then (cat', gone)
      else begin
        prerr_endline (Printf.sprintf "warning prune-kept: %s: a row of a member not given (%s) supports a row of one that is: nothing dropped"
                         cat.Catalog.k_name (String.concat " " gone));
        (cat, [])
      end
    end
  end

let given_of_rows files =
  let seen = Hashtbl.create 64 and out = ref [] in
  List.iter (fun f ->
      let ic = open_in f in
      (try while true do
           List.iter (fun c -> if c <> "" && not (Hashtbl.mem seen c) then (Hashtbl.replace seen c (); out := c :: !out))
             (String.split_on_char ' ' (input_line ic))
         done with End_of_file -> ());
      close_in ic) files;
  List.sort compare !out
