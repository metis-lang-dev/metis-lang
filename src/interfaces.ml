(* SPDX-License-Identifier: Apache-2.0 *)

let star = Tables.star

(* how many rows a member has, of the rows that name it: counted per kind of thing they are over. A row whose other
   cells name members yet to come (`*t`) stands for every member of t, so it is one row for each type under t, and a
   row over t and one over a type under it are one row for a member of the latter (spec 21 §4: `one` per kind). Rows
   with no such cell are counted as before, and stand beside each kind's. *)
let rows_of tree at rows =
  let kinds r = List.filteri (fun j _ -> j <> at) r
                |> List.filter_map (fun x -> if x <> "" && x.[0] = '*' then Some (String.sub x 1 (String.length x - 1)) else None) in
  let ts = List.sort_uniq compare (List.concat_map kinds rows) in
  if ts = [] then List.length rows else
    List.fold_left (fun n l ->
        let as_l r = List.mapi (fun j x -> if j <> at && x <> "" && x.[0] = '*' then star l else x) r in
        let for_l = List.filter (fun r -> List.for_all (fun t -> Catalog.under tree l t) (kinds r)) rows in
        max n (List.length (List.sort_uniq compare (List.map as_l for_l)))) 0 ts

(* a type with no rows of its own is a base when some type is under it: its members arrive in those, which have
   them (the interface's own type is one already) *)
let parent tree t = List.exists (fun (u, (up, _, _)) -> u <> t && up = Some t) tree

(* each interface with what has not the rows it asks for: (interface, its type, the type, constant or `*type`,
   predicate, how many rows): none, or more than one where it asks for `one`; a base's missing rows are there too,
   for `bases`, and `check` leaves them *)
let raw (cat : Catalog.t) =
  if cat.k_interfaces = [] then [] else
    let tree = cat.k_tree in
    let own t cs = match List.assoc_opt t tree with
      | Some (_, true, _) -> cs @ [ star t ] | _ -> cs in
    let tables = Tables.generic cat
        (List.sort_uniq compare (List.concat_map (fun (_, _, ps, _) -> ps) cat.k_interfaces)) in
    List.concat_map (fun (name, top, preds, marks) ->
        let has = List.map (fun p ->
            let seen = Hashtbl.create 64 in
            let at = Catalog.position tree top (List.assoc p cat.k_sigs) in
            Option.iter (fun i -> List.iter (fun row ->
                let c = List.nth row i in
                Hashtbl.replace seen c (row :: Option.value ~default:[] (Hashtbl.find_opt seen c)))
                (List.sort_uniq compare (List.assoc p tables))) at;
            (p, (Option.value ~default:0 at, seen))) preds in
        List.concat_map (fun (t, (_, _, cs)) ->
            if not (Catalog.under tree t top) then [] else
              List.concat_map (fun c ->
                  List.filter_map (fun (p, (at, seen)) ->
                      let n = rows_of tree at (Option.value ~default:[] (Hashtbl.find_opt seen c)) in
                      if n = 1 || (match List.assoc_opt p marks with
                          | Some "may" -> true | Some _ -> false | None -> n > 1) then None
                      else Some (name, top, t, c, p, n)) has)
                (own t cs)) tree) cat.k_interfaces

let based (cat : Catalog.t) (_, top, t, c, _, n) =
  n = 0 && c = star t && (t = top || parent cat.k_tree t)

let wrong cat = List.filter (fun w -> not (based cat w)) (raw cat)

let check cat =
  let f = ref [] in
  List.iter (fun (name, top, t, c, p, n) ->
      let whole = c = star t in
      let at = Catalog.src_of cat ("type/" ^ t)
      and about = [ ("interface", name); ("type", t); ("member", (if whole then t else c)); ("pred", p) ] in
      if n > 1 then
        Catalog.emit f "interface-many"
          (if whole then Printf.sprintf "interface %s: type '%s' gives %d rows of %s, one is asked for" name t n p
           else Printf.sprintf "interface %s: '%s' (type %s) has %d rows of %s, one is asked for" name c t n p)
          at (about @ [ ("rows", string_of_int n) ])
      else
        Catalog.emit f "interface-incomplete"
          (if whole then Printf.sprintf "interface %s: type '%s' gives no row of %s" name t p
           else Printf.sprintf "interface %s: '%s' (type %s) has no row of %s" name c t p)
          at about)
    (wrong cat);
  List.rev !f

let bases cat =
  List.sort_uniq compare (List.filter_map (fun ((_, _, t, _, _, _) as w) ->
      if based cat w then Some t else None) (raw cat))
