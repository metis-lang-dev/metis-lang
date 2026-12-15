(* SPDX-License-Identifier: Apache-2.0 *)

let star t = "*" ^ t

(* each interface with what lacks a row: (interface, type, constant or `*type`, predicate) *)
let missing (cat : Catalog.t) =
  if cat.k_interfaces = [] then [] else
    let tree = cat.k_tree in
    let own t cs = match List.assoc_opt t tree with
      | Some (_, true, _) -> cs @ [ star t ] | _ -> cs in
    let tables = Tables.rows ~clauses:(Catalog.static_world ~own cat)
        ~sigs:(cat.k_sigs @ List.map (fun (t, _) -> (":" ^ t, [ t ])) cat.k_types)
        ~members:(Catalog.members ~own tree)
        (List.sort_uniq compare (List.concat_map (fun (_, _, ps) -> ps) cat.k_interfaces)) in
    List.concat_map (fun (name, top, preds) ->
        let has = List.map (fun p ->
            let seen = Hashtbl.create 64 in
            let at = Catalog.position tree top (List.assoc p cat.k_sigs) in
            Option.iter (fun i -> List.iter (fun row -> Hashtbl.replace seen (List.nth row i) ())
                            (List.assoc p tables)) at;
            (p, seen)) preds in
        List.concat_map (fun (t, (_, _, cs)) ->
            if not (Catalog.under tree t top) then [] else
              List.concat_map (fun c ->
                  List.filter_map (fun (p, seen) ->
                      if Hashtbl.mem seen c then None else Some (name, top, t, c, p)) has)
                (own t cs)) tree) cat.k_interfaces

let check cat =
  let f = ref [] in
  List.iter (fun (name, top, t, c, p) ->
      if c <> star top then
        Catalog.emit f "interface-incomplete"
          (if c = star t then
             Printf.sprintf "interface %s: type '%s' gives no row of %s" name t p
           else Printf.sprintf "interface %s: '%s' (type %s) has no row of %s" name c t p)
          (Catalog.src_of cat ("type/" ^ t))
          [ ("interface", name); ("type", t); ("member", (if c = star t then t else c)); ("pred", p) ])
    (missing cat);
  List.rev !f

let bases cat =
  List.sort_uniq compare (List.filter_map (fun (_, top, _, c, _) ->
      if c = star top then Some top else None) (missing cat))
