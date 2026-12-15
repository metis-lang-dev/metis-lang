(* SPDX-License-Identifier: Apache-2.0 *)
type pattern = string * string list

type clause_schema = {
  cs_name : string; cs_stage : string;
  cs_vars : (string * string) list;
  cs_consume : pattern list; cs_produce : pattern list;
  cs_persist : pattern list; cs_guards : pattern list;
  cs_distinct : (string * string) list;
  cs_weight : float }

type link_schema = {
  ls_name : string; ls_pre : string; ls_post : string;
  ls_weight : float;
  ls_first : bool;
  ls_vars : (string * string) list;
  ls_consume : pattern list; ls_produce : pattern list;
  ls_persist : pattern list; ls_guards : pattern list;
  ls_distinct : (string * string) list }

type horn_clause = {
  h_head : pattern; h_body : pattern list; h_vars : string list }

type payload =
  | PSchema of clause_schema
  | PLink of link_schema
  | PHorn of horn_clause

type entry = {
  e_name : string; e_layer : string; e_comment : string;
  e_payload : payload;
  e_src : Diag.src }   (* the decl's diagnostic slice (spec 08) *)

type t = {
  k_name : string; k_version : int;
  k_layers : string list; k_stages : string list;
  k_types : (string * string list) list;     (* name -> every member, its subtypes' too *)
  k_tree : (string * (string option * bool * string list)) list;
    (* name -> the type it is under, open?, the constants declared in it (spec 21) *)
  k_namespaces : (string * (string list * string list)) list;
  k_preds : (string * string) list;
  k_bwd : string list;
  k_sigs : (string * string list) list;
  k_entries : entry list;
  k_abstract : string list;   (* abstract types left abstract (spec 12) *)
  k_families : (string * string list * string list) list;   (* name, members, the types it is over ([]: overall) *)
  k_invariants : (string * string list * int * string list) list;
  k_interfaces : (string * string * string list * (string * string) list) list;   (* name, type, static predicates, the marks `one` and `may` (spec 21 §4) *)
    (* the closure declarations (spec/00 §5a), the base's first: not in the
       canonical key, not on the wire; a pack's rules are checked against them *)
  k_srcs : (string * Diag.src) list }
  (* decl slices for catalog-level / admission diagnostics (spec 08),
     keyed "pred/x", "bwd/x", "namespace/y", "type/t", "types/t" *)

(* -- the type tree (spec 21) -------------------------------------------- *)

type tree = (string * (string option * bool * string list)) list

let children tree t =
  List.filter_map (fun (n, (p, _, _)) -> if p = Some t then Some n else None) tree

(* a type's members: its own constants, then each subtype's, in declaration
   order; a constant met twice keeps its first place *)
let rec members ?(own = fun _ cs -> cs) tree t =
  let mine = match List.assoc_opt t tree with Some (_, _, cs) -> own t cs | None -> [] in
  match children tree t with
  | [] -> mine
  | subs ->
    let seen = Hashtbl.create 64 in
    List.filter (fun c -> not (Hashtbl.mem seen c) && (Hashtbl.add seen c (); true))
      (mine @ List.concat_map (members ~own tree) subs)

(* every member of `a` is one of `b` *)
let rec under tree a b =
  a = b || (match List.assoc_opt a tree with Some (Some p, _, _) -> under tree p b | _ -> false)

(* members may arrive at run time: in the type or in one under it *)
let rec is_open tree t =
  (match List.assoc_opt t tree with Some (_, o, _) -> o | None -> false)
  || List.exists (is_open tree) (children tree t)

let position tree t args =
  let rec go i = function
    | [] -> None
    | a :: r -> if under tree a t || under tree t a then Some i else go (i + 1) r in
  go 0 args

(* the static clauses, and a fact `:t(c)` for each member of a type that an
   `X : t` premise names *)
let static_world ?own cat =
  let horn = List.filter_map (fun e -> match e.e_payload with PHorn h -> Some h | _ -> None)
      cat.k_entries in
  let named = List.sort_uniq compare (List.concat_map (fun h ->
      List.filter Ast.is_type_atom (List.map fst h.h_body)) horn) in
  horn @ List.concat_map (fun p ->
      List.map (fun c -> { h_head = (p, [ c ]); h_body = []; h_vars = [] })
        (members ?own cat.k_tree (String.sub p 1 (String.length p - 1)))) named

let is_upper s = s <> "" && s.[0] >= 'A' && s.[0] <= 'Z'

(* the legacy finding string + its structured diagnostic, together
   (metispy typing._emit) *)
let emit f code text src data =
  f := text :: !f;
  Diag.emit (Diag.make code text src data)

let check_patterns e vars patterns mode preds namespaces bwd f =
  List.iter (fun (pred, args) ->
      if List.mem pred bwd then
        emit f "bwd-as-resource"
          (Printf.sprintf "%s: bwd predicate '%s' used as a resource (%s)"
             e.e_name pred mode) e.e_src
          [ ("pred", pred); ("mode", mode) ]
      else match List.assoc_opt pred preds with
        | None ->
          emit f "pred-undeclared"
            (Printf.sprintf "%s: undeclared predicate '%s' (%s)"
               e.e_name pred mode) e.e_src
            [ ("pred", pred); ("mode", mode) ]
        | Some space ->
          let (produce, consume) =
            match List.assoc_opt space namespaces with
            | Some ns -> ns | None -> ([], []) in
          List.iter (fun (m, allowed) ->
              if mode = m && not (List.mem e.e_layer allowed) then
                emit f ("containment-" ^ m)
                  (Printf.sprintf
                     "%s: layer '%s' may not %s '%s' (namespace '%s')"
                     e.e_name e.e_layer m pred space) e.e_src
                  [ ("layer", e.e_layer); ("pred", pred);
                    ("namespace", space) ])
            [ ("produce", produce); ("consume", consume) ];
          ignore args; ignore vars)
    patterns

let check_entry cat e =
  let f = ref [] in
  let src = e.e_src in
  if String.trim e.e_comment = "" then
    emit f "comment-missing"
      (Printf.sprintf "%s: missing comment (the unit a human approves \
                       is mandatory)" e.e_name) src
      [ ("entry", e.e_name) ];
  if not (List.mem e.e_layer cat.k_layers) then begin
    emit f "layer-unknown"
      (Printf.sprintf "%s: unknown layer '%s'" e.e_name e.e_layer) src
      [ ("layer", e.e_layer) ];
    List.rev !f
  end else begin
    (* a variable's type is a signature's (the compiler infers it), and
       a signature naming an undeclared type is type-unknown at compile
       time (spec 12; var-type-unknown is retired) *)
    let guard_not_bwd pred =
      if not (List.mem pred cat.k_bwd) then
        emit f "guard-not-bwd"
          (Printf.sprintf "%s: guard on non-bwd predicate '%s' — guards \
                           are Horn premises only" e.e_name pred) src
          [ ("pred", pred) ] in
    (match e.e_payload with
     | PHorn hc ->
       if not (List.mem (fst hc.h_head) cat.k_bwd) then
         emit f "horn-head-not-bwd"
           (Printf.sprintf "%s: horn head '%s' not a declared bwd \
                            predicate" e.e_name (fst hc.h_head)) src
           [ ("pred", fst hc.h_head) ];
       List.iter (fun (bp, _) ->
           if not (List.mem bp cat.k_bwd || Ast.is_type_atom bp) then
             emit f "horn-body-not-bwd"
               (Printf.sprintf "%s: horn body '%s' not bwd — the Horn \
                                world is closed" e.e_name bp) src
               [ ("pred", bp) ])
         hc.h_body
     | PSchema sc ->
       if not (List.mem sc.cs_stage cat.k_stages) then
         emit f "stage-unknown"
           (Printf.sprintf "%s: unknown stage '%s'" e.e_name sc.cs_stage)
           src [ ("stage", sc.cs_stage) ];
       check_patterns e sc.cs_vars sc.cs_consume "consume"
         cat.k_preds cat.k_namespaces cat.k_bwd f;
       check_patterns e sc.cs_vars sc.cs_produce "produce"
         cat.k_preds cat.k_namespaces cat.k_bwd f;
       check_patterns e sc.cs_vars sc.cs_persist "read"
         cat.k_preds cat.k_namespaces cat.k_bwd f;
       List.iter (fun (pred, args) ->
           guard_not_bwd pred;
           List.iter (fun a ->
               if is_upper a && List.assoc_opt a sc.cs_vars = None then
                 emit f "guard-var-undeclared"
                   (Printf.sprintf "%s: guard uses undeclared var '%s'"
                      e.e_name a) src [ ("var", a) ])
             args)
         sc.cs_guards
     | PLink ls ->
       if not (List.mem ls.ls_pre cat.k_stages)
       || not (List.mem ls.ls_post cat.k_stages) then
         emit f "link-stage-unknown"
           (Printf.sprintf "%s: link stage(s) '%s'->'%s' unknown"
              e.e_name ls.ls_pre ls.ls_post) src
           [ ("pre", ls.ls_pre); ("post", ls.ls_post) ];
       check_patterns e ls.ls_vars ls.ls_consume "consume"
         cat.k_preds cat.k_namespaces cat.k_bwd f;
       check_patterns e ls.ls_vars ls.ls_produce "produce"
         cat.k_preds cat.k_namespaces cat.k_bwd f;
       check_patterns e ls.ls_vars ls.ls_persist "read"
         cat.k_preds cat.k_namespaces cat.k_bwd f;
       List.iter (fun (pred, _) -> guard_not_bwd pred) ls.ls_guards);
    List.rev !f
  end

exception Catalog_error of string list

let src_of cat key = match List.assoc_opt key cat.k_srcs with
  | Some s -> s | None -> Diag.no_src

let typecheck cat =
  let f = ref [] in
  List.iter (fun (p, space) ->
      if List.assoc_opt space cat.k_namespaces = None then
        emit f "pred-namespace-unknown"
          (Printf.sprintf "predicate '%s': unknown namespace '%s'" p space)
          (src_of cat ("pred/" ^ p))
          [ ("pred", p); ("namespace", space) ];
      if List.mem p cat.k_bwd then
        emit f "pred-resource-and-bwd"
          (Printf.sprintf "predicate '%s' declared both resource and bwd" p)
          (src_of cat ("pred/" ^ p)) [ ("pred", p) ])
    cat.k_preds;
  List.iter (fun (name, (produce, consume)) ->
      List.iter (fun layer ->
          if not (List.mem layer cat.k_layers) then
            emit f "namespace-layer-unknown"
              (Printf.sprintf "namespace '%s': unknown layer '%s'" name
                 layer)
              (src_of cat ("namespace/" ^ name))
              [ ("namespace", name); ("layer", layer) ])
        (* sorted, deterministic (metispy _layer_order) *)
        (List.sort_uniq compare (produce @ consume)))
    cat.k_namespaces;
  let head = List.rev !f in
  head @ List.concat_map (check_entry cat) cat.k_entries

let incomplete cat =
  let f = ref [] in
  List.iter (fun t ->
      let src = src_of cat ("types/" ^ t) in
      let decl = match src.Diag.s_subject with
        | l :: _ when l <> "" -> String.sub l 0 (String.length l - 1)
        | _ -> Printf.sprintf "types (%s)" t in
      emit f "type-incomplete"
        (Printf.sprintf "type '%s' has no members: declared by `%s`, \
                         completed by no `type %s {\xe2\x80\xa6}` \xe2\x80\x94 the \
                         instance that includes this file supplies it"
           t decl t) src [ ("type", t) ])
    cat.k_abstract;
  List.rev !f

let admit base pack =
  let f = ref [] in
  let ps = src_of pack in
  List.iter (fun (t, _) ->
      (* a pack may complete the base's abstract type (spec 12 P5) *)
      if List.mem_assoc t base.k_types && not (List.mem t base.k_abstract)
         && not (List.mem t pack.k_abstract) then
        emit f "pack-redeclares"
          (Printf.sprintf "pack redeclares type '%s'" t) (ps ("type/" ^ t))
          [ ("kind", "type"); ("name", t) ])
    pack.k_types;
  List.iter (fun (n, _, _, _) ->
      if List.exists (fun (b, _, _, _) -> b = n) base.k_interfaces then
        emit f "pack-redeclares"
          (Printf.sprintf "pack redeclares interface '%s'" n)
          (ps ("interface/" ^ n)) [ ("kind", "interface"); ("name", n) ])
    pack.k_interfaces;
  List.iter (fun (n, _) ->
      if List.mem_assoc n base.k_namespaces then
        emit f "pack-redeclares"
          (Printf.sprintf "pack redeclares namespace '%s'" n)
          (ps ("namespace/" ^ n)) [ ("kind", "namespace"); ("name", n) ])
    pack.k_namespaces;
  List.iter (fun (p, space) ->
      if List.mem_assoc p base.k_preds || List.mem p base.k_bwd then
        emit f "pack-redeclares"
          (Printf.sprintf "pack redeclares predicate '%s'" p)
          (ps ("pred/" ^ p)) [ ("kind", "predicate"); ("name", p) ]
      else if List.mem_assoc space base.k_namespaces then
        emit f "pack-claims-base-namespace"
          (Printf.sprintf "pack claims base namespace '%s' for '%s' — \
                           packs own only their namespaces" space p)
          (ps ("pred/" ^ p)) [ ("pred", p); ("namespace", space) ])
    pack.k_preds;
  List.iter (fun p ->
      if List.mem p base.k_bwd || List.mem_assoc p base.k_preds then
        emit f "pack-redeclares"
          (Printf.sprintf "pack redeclares bwd predicate '%s'" p)
          (ps ("bwd/" ^ p)) [ ("kind", "bwd predicate"); ("name", p) ])
    pack.k_bwd;
  let short n = match String.rindex_opt n '/' with
    | Some i -> String.sub n (i + 1) (String.length n - i - 1) | None -> n in
  let base_rule name = List.exists (fun b -> match b.e_payload with
      | PSchema _ -> short b.e_name = name
      | _ -> false) base.k_entries in
  let base_link name = List.exists (fun b -> match b.e_payload with
      | PLink _ -> short b.e_name = name
      | _ -> false) base.k_entries in
  let base_any_rule name = List.exists (fun b -> match b.e_payload with
      | PSchema _ -> short b.e_name = name || Ast.rule_base (short b.e_name) = name
      | _ -> false) base.k_entries in
  let redeclared e =
    emit f "pack-redeclares"
      (Printf.sprintf "pack redeclares rule '%s'" (short e.e_name)) e.e_src
      [ ("kind", "rule"); ("name", short e.e_name) ] in
  List.iter (fun e -> match e.e_payload with
      | PSchema _ when base_any_rule (short e.e_name) || base_rule (Ast.rule_base (short e.e_name)) -> redeclared e
      | PSchema _ when base_link (short e.e_name) || base_link (Ast.rule_base (short e.e_name)) -> redeclared e
      | PLink _ when base_link (short e.e_name) || base_any_rule (short e.e_name) -> redeclared e
      | _ -> ()) pack.k_entries;
  List.iter (fun s ->
      if not (List.mem s base.k_stages) then
        emit f "pack-adds-stage"
          (Printf.sprintf "pack adds stage '%s' — stage set is the \
                           kernel's" s)
          { Diag.s_loc = { Diag.file = ""; line = 0; col = 0;
                           decl = "stages" };
            s_subject = [ Printf.sprintf "stages (%s)."
                            (String.concat " " pack.k_stages) ];
            s_context = []; s_layers = "" }
          [ ("stage", s) ])
    pack.k_stages;
  (* a pack's type under the base's adds members to it: only an open one
     takes them *)
  List.iter (fun (t, (parent, _, _)) -> match parent with
      | Some p when List.mem_assoc p base.k_tree && not (is_open base.k_tree p) ->
        emit f "pack-extends-closed"
          (Printf.sprintf "pack puts type '%s' under '%s', which is closed" t p)
          (ps ("type/" ^ t)) [ ("type", t); ("parent", p) ]
      | _ -> ()) pack.k_tree;
  if !f <> [] then raise (Catalog_error (List.rev !f));
  let completes t = List.mem_assoc t pack.k_types
                    && not (List.mem t pack.k_abstract) in
  let tree = List.map (fun (t, d) ->
      (t, if completes t then List.assoc t pack.k_tree else d)) base.k_tree
    @ List.filter (fun (t, _) -> not (List.mem_assoc t base.k_tree)) pack.k_tree in
  let merged = {
    k_name = base.k_name ^ "+" ^ pack.k_name;
    k_version = base.k_version;
    k_layers = base.k_layers; k_stages = base.k_stages;
    k_sigs = base.k_sigs @ pack.k_sigs;
    k_types = List.map (fun (t, cs) ->
        (t, if completes t || children tree t <> [] then members tree t else cs))
        base.k_types
      @ List.filter (fun (t, _) -> not (List.mem_assoc t base.k_types))
        pack.k_types;
    k_tree = tree;
    k_namespaces = base.k_namespaces @ pack.k_namespaces;
    k_preds = base.k_preds @ pack.k_preds;
    k_bwd = base.k_bwd @ pack.k_bwd;
    k_entries = base.k_entries @ pack.k_entries;
    k_abstract = List.filter (fun t -> not (completes t)) base.k_abstract
      @ List.filter (fun t -> not (List.mem_assoc t base.k_types))
        pack.k_abstract;
    k_families = pack.k_families; k_invariants = pack.k_invariants;
    k_interfaces = base.k_interfaces @ pack.k_interfaces;
      (* the pack's compile listed the base's before its own (metispy CatalogDoc.families) *)
    k_srcs = pack.k_srcs @ base.k_srcs } in
  match typecheck merged with
  | [] -> merged
  | fs -> raise (Catalog_error fs)

(* the types the program's variables range over: its rules', its links', its static clauses' *)
let ranged cat =
  let of_static (p, args) vars =
    let sg = if p <> "" && p.[0] = ':' then [ String.sub p 1 (String.length p - 1) ]
      else Option.value (List.assoc_opt p cat.k_sigs) ~default:[] in
    if List.length sg <> List.length args then []
    else List.filter_map (fun (a, t) -> if List.mem a vars then Some t else None)
        (List.combine args sg) in
  List.sort_uniq compare (List.concat_map (fun e -> match e.e_payload with
      | PSchema s -> List.map snd s.cs_vars
      | PLink l -> List.map snd l.ls_vars
      | PHorn h -> List.concat_map (fun a -> of_static a h.h_vars) (h.h_head :: h.h_body))
      cat.k_entries)

(* a variable over an open type cannot be grounded: its values are not all
   here. An open type no variable ranges over changes no event *)
let opened cat =
  let f = ref [] in
  let vs = ranged cat in
  List.iter (fun (t, (_, o, _)) ->
      if o && List.exists (fun v -> under cat.k_tree t v) vs then
        emit f "type-open"
          (Printf.sprintf "type '%s' is open: its members arrive at run time, so no table of \
                           events holds the program" t)
          (src_of cat ("type/" ^ t)) [ ("type", t) ]) cat.k_tree;
  List.rev !f

(* the program over stated members: each open type closed with the constants
   given for it (none: the ones it declares) *)
let with_members cat given =
  let bad t fmt = Printf.ksprintf (fun s -> failwith (Printf.sprintf "members %s: %s" t s)) fmt in
  let here = List.concat_map (fun (_, (_, _, cs)) -> cs) cat.k_tree in
  let stated = Hashtbl.create 16 in
  List.iter (fun (t, cs) ->
      (match List.assoc_opt t cat.k_tree with
       | Some (_, true, _) -> ()
       | Some _ -> bad t "the type is closed"
       | None -> bad t "no such type");
      List.iter (fun c ->
          if List.mem c here then bad t "'%s' is declared in the program" c;
          if Hashtbl.mem stated c then bad t "'%s' is stated twice" c;
          Hashtbl.replace stated c ()) cs) given;
  let tree = List.map (fun (t, (p, _, cs)) ->
      (t, (p, false, cs @ List.concat_map (fun (u, ms) -> if u = t then ms else []) given)))
      cat.k_tree in
  (* they stand where the runtime puts a member that arrived: after every
     declared one, bytewise, whatever type they are of (spec 21 §5) *)
  let placed t =
    let (late, declared) = List.partition (Hashtbl.mem stated) (members tree t) in
    declared @ List.sort compare late in
  { cat with k_tree = tree;
             k_types = List.map (fun (t, cs) ->
                 (t, if List.mem t cat.k_abstract then cs else placed t)) cat.k_types }

(* an `#init` atom's variable: what stands before and after it, its type *)
let start_variable cat atom =
  let bad fmt = Printf.ksprintf (fun s -> failwith (Printf.sprintf "#init %s: %s" atom s)) fmt in
  match String.index_opt atom '(' with
  | None -> None
  | Some i ->
    let pred = String.sub atom 0 i in
    let args = String.split_on_char ',' (String.sub atom (i + 1) (String.length atom - i - 2)) in
    let upper a = a <> "" && a.[0] >= 'A' && a.[0] <= 'Z' in
    match List.filter upper args with
    | [] -> None
    | [ v ] ->
      (match List.assoc_opt pred cat.k_sigs with
       | Some sg when List.length sg = List.length args && not (List.mem pred cat.k_bwd) ->
         let rec split before = function
           | (a, t) :: rest when a = v -> (List.rev before, t, List.map fst rest)
           | (a, _) :: rest -> split (a :: before) rest
           | [] -> assert false in
         let before, t, after = split [] (List.combine args sg) in
         Some (t, fun c -> Printf.sprintf "%s(%s)" pred (String.concat "," (before @ c :: after)))
       | Some _ -> bad "not %s as it is declared" pred
       | None -> bad "no predicate %s" pred)
    | _ -> bad "one variable, at one place"

let start cat init =
  let named = List.filter (fun (a, _) -> start_variable cat a = None) init in
  let given = Hashtbl.create 16 in
  List.iter (fun (a, _) -> Hashtbl.replace given a ()) named;
  List.filter (fun (_, n) -> n > 0) @@
  List.concat_map (fun (a, n) -> match start_variable cat a with
      | None -> [ (a, n) ]
      | Some (t, atom) ->
        List.filter_map (fun c ->
            let a = atom c in
            if Hashtbl.mem given a then None else (Hashtbl.replace given a (); Some (a, n)))
          (Option.value (List.assoc_opt t cat.k_types) ~default:[])) init

(* the first atom over a name that no one declared, where members arrive *)
let unknown_member cat init =
  List.find_map (fun (a, _) -> match String.index_opt a '(' with
      | None -> None
      | Some i ->
        let pred = String.sub a 0 i
        and args = String.split_on_char ',' (String.sub a (i + 1) (String.length a - i - 2)) in
        match List.assoc_opt pred cat.k_sigs with
        | Some sg when List.length sg = List.length args ->
          List.find_map (fun (c, t) ->
              if is_open cat.k_tree t && not (List.mem c (List.assoc t cat.k_types)) then Some (a, c, t)
              else None) (List.combine args sg)
        | _ -> None) init

let brought cat init =
  List.filter (fun (a, n) -> n > 0 && match start_variable cat a with
    | Some (t, _) -> is_open cat.k_tree t | None -> false) init
