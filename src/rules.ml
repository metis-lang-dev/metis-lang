(* SPDX-License-Identifier: Apache-2.0 *)

let atom (p, args) =
  if args = [] then p else Printf.sprintf "%s(%s)" p (String.concat "," args)

let section tag = function
  | [] -> ""
  | xs -> Printf.sprintf " ; %s %s" tag (String.concat " " xs)

let pairs l = List.concat_map (fun (a, b) -> [ a; b ]) l

let refuse (cat : Catalog.t) =
  List.iter (fun check -> match check cat with
      | [] -> ()
      | fs -> raise (Catalog.Catalog_error fs)) [ Catalog.incomplete; Interfaces.check ]

let tables cat wanted =
  List.concat_map (fun (p, rows) ->
      Printf.sprintf "H %s" p :: List.map (fun r -> "h " ^ String.concat " " r) rows)
    (Tables.generic cat wanted)

(* format 2 has a cell `=i`: a reader of format 1 would take it for a constant, and refuses the file *)
let format letter tables =
  let same l = String.length l > 2 && String.sub l 0 2 = "h "
               && List.exists Tables.same_cell (String.split_on_char ' ' l) in
  letter ^ (if List.exists same tables then " 2" else " 1")

let types bases (cat : Catalog.t) keep =
  List.filter_map (fun (t, (parent, opened, cs)) ->
      if not (keep t) then None else
        Some ("T " ^ String.concat " " (t :: Option.value ~default:"-" parent
                                        :: (if not opened then "closed" else if List.mem t bases then "base" else "open") :: cs)))
    cat.k_tree

let rows (cat : Catalog.t) =
  refuse cat;
  if cat.k_interfaces = [] then failwith "no interface is declared: it names the rows there are to write";
  let tops = List.map (fun (_, t, _, _) -> t) cat.k_interfaces in
  let tables = tables cat (List.sort_uniq compare (List.concat_map (fun (_, _, ps, _) -> ps) cat.k_interfaces)) in
  let inside t = List.exists (fun top -> Catalog.under cat.k_tree t top) tops in
  [ Printf.sprintf "# metis rows \xe2\x80\x94 catalog %s v%d; GENERATED, do not edit." cat.k_name cat.k_version;
    format "W" tables ]
  @ List.map (fun (n, t, ps, _) -> String.concat " " ("E" :: n :: t :: ps)) cat.k_interfaces
  @ types (Interfaces.bases cat) cat inside
  @ tables

let lines (cat : Catalog.t) (ports : Compile.ports) init steps =
  refuse cat;
  let start = Catalog.start cat init in
  (match Catalog.unknown_member cat start with
   | None -> ()
   | Some (a, c, t) ->
     failwith (Printf.sprintf "#init %s: '%s' is no %s of the program; what one that arrives starts with is said \
                               with a variable, and who is there in a case with `#member`" a c t));
  let bases = Interfaces.bases cat in
  let idx s =
    let rec go i = function
      | [] -> failwith ("unknown stage: " ^ s)
      | x :: r -> if x = s then i else go (i + 1) r in
    go 0 cat.k_stages in
  let weight name = match List.assoc_opt name ports.p_weight_refs with
    | None -> ""
    | Some r -> Printf.sprintf " ; w %s %d%s" r.Compile.w_factor
                  (if r.Compile.w_compl then 1 else 0)
                  (String.concat "" (List.map (fun a -> " " ^ a) r.Compile.w_args)) in
  let rule ~first ~stage ~post ~w ~name ~vars ~consume ~produce ~persist ~guards ~distinct =
    Printf.sprintf "%s %d %d %s %s%s%s%s%s%s%s%s" (if first then "F" else "R") stage post (Wire.weight_text w) name
      (section "v" (pairs vars)) (section "c" (List.map atom consume))
      (section "o" (List.map atom produce)) (section "p" (List.map atom persist))
      (section "g" (List.map atom guards)) (section "d" (pairs distinct)) (weight name) in
  let rules = List.filter_map (fun (e : Catalog.entry) ->
      match e.e_payload with
      | Catalog.PSchema s ->
        Some (rule ~first:false ~stage:(idx s.cs_stage) ~post:(-1) ~w:s.cs_weight ~name:s.cs_name
                ~vars:s.cs_vars ~consume:s.cs_consume ~produce:s.cs_produce
                ~persist:s.cs_persist ~guards:s.cs_guards ~distinct:s.cs_distinct)
      | Catalog.PLink l ->
        Some (rule ~first:l.ls_first ~stage:(idx l.ls_pre) ~post:(idx l.ls_post) ~w:l.ls_weight ~name:l.ls_name
                ~vars:l.ls_vars ~consume:l.ls_consume ~produce:l.ls_produce
                ~persist:l.ls_persist ~guards:l.ls_guards ~distinct:l.ls_distinct)
      | Catalog.PHorn _ -> None) cat.k_entries in
  let guarded = List.sort_uniq compare (List.concat_map (fun (e : Catalog.entry) ->
      match e.e_payload with
      | Catalog.PSchema s -> List.map fst s.cs_guards
      | Catalog.PLink l -> List.map fst l.ls_guards
      | Catalog.PHorn _ -> []) cat.k_entries) in
  let tables = tables cat guarded in
  let port kind names = List.map (fun n -> Printf.sprintf "B %s %s" kind n)
      (List.sort compare names) in
  [ Printf.sprintf "# metis rule-wire artifact \xe2\x80\x94 catalog %s v%d; \
                    GENERATED, do not edit." cat.k_name cat.k_version;
    format "M" tables;
    Printf.sprintf "N %d 0" (List.length cat.k_stages);
    "G " ^ String.concat " " cat.k_stages ]
  @ port "in" ports.p_inputs @ port "out" ports.p_outputs
  @ port "guard" (List.map fst ports.p_guards)
  @ port "weight" (List.map fst ports.p_weights)
  @ (if List.exists (fun r -> r.[0] = 'F') rules then [ Wire.needs_first ] else [])
  @ types bases cat (fun _ -> true)
  @ List.map (fun (p, _) -> "P " ^ String.concat " " (p :: List.assoc p cat.k_sigs)) cat.k_preds
  @ tables @ rules
  @ List.map (fun (a, n) -> Printf.sprintf "A %s %d" a n) (List.sort compare (Catalog.brought cat init))
  @ [ "I" ^ String.concat "" (List.map (fun (a, n) -> Printf.sprintf " %s %d" a n)
                                (List.sort compare start));
      Printf.sprintf "S %d" steps ]

let is_rules = List.exists (fun l -> l = "M 1" || l = "M 2")
let file lines = if is_rules lines then "rules.wire" else "ground.wire"

let key lines ~stage init =
  let body = List.filter (fun l -> l <> "" && not (List.mem l.[0] [ '#'; 'M'; 'I'; 'S' ])) lines in
  let counts = List.sort compare (List.filter_map (fun (a, n) ->
      if n > 0 then Some (Printf.sprintf "i %s:%d" a n) else None) init) in
  Sha256.hex (String.concat "\n" (body @ (("init-stage " ^ stage) :: counts)) ^ "\n")
