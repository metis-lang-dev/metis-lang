(* SPDX-License-Identifier: Apache-2.0 *)

let star t = "*" ^ t

(* each interface with what has not the rows it asks for: (interface, its type, the type, constant or `*type`,
   predicate, how many rows): none, or more than one where it asks for `one` *)
let wrong (cat : Catalog.t) =
  if cat.k_interfaces = [] then [] else
    let tree = cat.k_tree in
    let own t cs = match List.assoc_opt t tree with
      | Some (_, true, _) -> cs @ [ star t ] | _ -> cs in
    let tables = Tables.rows ~clauses:(Catalog.static_world ~own cat)
        ~sigs:(cat.k_sigs @ List.map (fun (t, _) -> (":" ^ t, [ t ])) cat.k_types)
        ~members:(Catalog.members ~own tree)
        (List.sort_uniq compare (List.concat_map (fun (_, _, ps, _) -> ps) cat.k_interfaces)) in
    List.concat_map (fun (name, top, preds, marks) ->
        let has = List.map (fun p ->
            let seen = Hashtbl.create 64 in
            let at = Catalog.position tree top (List.assoc p cat.k_sigs) in
            Option.iter (fun i -> List.iter (fun row ->
                let c = List.nth row i in
                Hashtbl.replace seen c (1 + Option.value ~default:0 (Hashtbl.find_opt seen c)))
                (List.sort_uniq compare (List.assoc p tables))) at;
            (p, seen)) preds in
        List.concat_map (fun (t, (_, _, cs)) ->
            if not (Catalog.under tree t top) then [] else
              List.concat_map (fun c ->
                  List.filter_map (fun (p, seen) ->
                      let n = Option.value ~default:0 (Hashtbl.find_opt seen c) in
                      if n = 1 || (match List.assoc_opt p marks with
                          | Some "may" -> true | Some _ -> false | None -> n > 1) then None
                      else Some (name, top, t, c, p, n)) has)
                (own t cs)) tree) cat.k_interfaces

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
      else if c <> star top then
        Catalog.emit f "interface-incomplete"
          (if whole then Printf.sprintf "interface %s: type '%s' gives no row of %s" name t p
           else Printf.sprintf "interface %s: '%s' (type %s) has no row of %s" name c t p)
          at about)
    (wrong cat);
  List.rev !f

let bases cat =
  List.sort_uniq compare (List.filter_map (fun (_, top, _, c, _, n) ->
      if c = star top && n = 0 then Some top else None) (wrong cat))
