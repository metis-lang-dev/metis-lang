(* SPDX-License-Identifier: Apache-2.0 *)
(* Case-manifest driver: the OCaml side of the parity gate
   (02-ocaml-contracts). Emits the symbolic wire for each case;
   compare against cpp/parity/ir_goldens.txt with referee floats
   stripped. Manifest paths resolve relative to the manifest file. *)

type case = {
  mutable c_name : string;
  mutable c_llp : string;
  mutable c_pack : string option;
  mutable c_init : (string * int) list;
  mutable c_members : (string * string list) list;   (* who is there, of the open types (spec 21 §3) *)
  mutable c_steps : int;
  mutable c_seeds : int;
  mutable c_unknowns : string list;
  mutable c_queries : string list;
  mutable c_liks : (string * int) list list;
  mutable c_interactive : string list;
  mutable c_instrument : string list list }   (* spec/16: belief, port,
                                                  evaluate, expect, level *)

let fresh () = { c_name = ""; c_llp = ""; c_pack = None;
                 c_init = []; c_members = []; c_steps = 0; c_seeds = 0;
                 c_unknowns = []; c_queries = []; c_liks = [];
                 c_interactive = []; c_instrument = [] }

let split_ws s =
  List.filter (fun x -> x <> "") (String.split_on_char ' ' s)

let parse_clamp tok =
  match String.index_opt tok '=' with
  | Some i -> (String.sub tok 0 i,
               int_of_string
                 (String.sub tok (i + 1) (String.length tok - i - 1)))
  | None -> failwith ("bad clamp: " ^ tok)

let parse_llp dir p =
  let path = Filename.concat dir p in
  Compile.resolve_includes (Parser.parse_file path)
    (Filename.dirname path)

(* advisory compile warnings (never gating) go to stderr *)
let compile_warn ?base ast =
  let r = match base with
    | None -> Compile.compile ast
    | Some b -> Compile.compile ~base:b ast in
  List.iter (fun w -> prerr_endline ("warning: " ^ w)) (Compile.warnings ());
  r

(* the program over the members the case states *)
let peopled c cat =
  if c.c_members = [] then cat else Catalog.with_members cat c.c_members

let build dir c =
  let base_ast = parse_llp dir c.c_llp in
  match c.c_pack with
  | None ->
    let (cat, ports) = compile_warn base_ast in
    let cat = peopled c cat in
    (cat, ports, Ground.ground cat c.c_init)
  | Some pp ->
    (* the pack path: compile base, compile pack against it, admit
       (containment), ground the merged catalog. Hooks come from the
       BASE ports (a pack that adds weight ports would merge them —
       out of corpus scope), horn from the merged catalog. *)
    let (bcat, bports) = compile_warn base_ast in
    let pack_ast = parse_llp dir pp in
    let (pcat, _) =
      compile_warn ~base:(bcat, base_ast) pack_ast in
    let merged = peopled c (Catalog.admit bcat pcat) in
    (merged, bports, Ground.ground merged c.c_init)

let run_case dir c =
  let (cat, ports, prog) = build dir c in
  let hooks_tbl = Ports.hooks prog ports cat in
  let hooks name = List.assoc_opt name hooks_tbl in
  let em = Factorize.emit prog c.c_steps hooks c.c_unknowns in
  List.iter print_endline
    (Ir.case_lines c.c_name em prog (List.rev c.c_queries)
       (List.rev c.c_liks))

let key_case dir c =
  let (_, _, prog) = build dir c in
  Printf.printf "K %s %s\n" c.c_name (Nets.program_key prog);
  (* each include: where it resolved (dir | root | std | home) and the key of
     what it resolved to — a key never rests on an unprinted environment *)
  List.iter (fun p ->
      let path = Filename.concat dir p in
      List.iter (fun (spec, place, file, hiding) ->
          Printf.printf "I %s %s %s %s%s\n" c.c_name place spec
            (Sha256.hex (Ast.pretty (Ast.strip_locs (Parser.parse_file file)))) (Ast.hiding_str hiding))
        (Compile.include_list (Parser.parse_file path) (Filename.dirname path)))
    (c.c_llp :: (match c.c_pack with Some p -> [p] | None -> []))

let roundtrip_case dir c =
  (* the interpretability contract: parse (pretty a) = a, checked on
     the UNRESOLVED source (includes stay declarations) *)
  List.iter (fun p ->
      let path = Filename.concat dir p in
      let a = Parser.parse_file path in
      (* locations are diagnostics-only: compare with them stripped *)
      if Ast.strip_locs (Parser.parse (Ast.pretty a))
         <> Ast.strip_locs a then begin
        Printf.eprintf "roundtrip FAILED: %s\n" p; exit 1
      end;
      Printf.printf "R %s ok\n" p)
    (c.c_llp :: (match c.c_pack with Some p -> [p] | None -> []))

let sample_case dir c =
  let (_, _, prog) = build dir c in
  Printf.printf "B %s %d %s\n" c.c_name c.c_steps
    (Nets.program_key prog);
  print_string (Nets.canonical_string prog);
  Printf.printf "E %d\n"
    (Array.length (Refsample.canonical_events prog));
  for seed = 1 to c.c_seeds do
    let (trace, final) = Refsample.run_trace prog c.c_steps seed in
    (match trace with
     | [] -> Printf.printf "R %d 0\n" seed
     | _ ->
       Printf.printf "R %d %d %s\n" seed (List.length trace)
         (String.concat " " (List.map string_of_int trace)));
    print_endline (Refsample.final_line seed final)
  done;
  print_endline "."

let selftest () =
  (* FIPS 180-4 vectors *)
  let want = [
    ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991\
          b7852b855");
    ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410f\
             f61f20015ad") ] in
  List.iter (fun (s, w) ->
      if Sha256.hex s <> w then begin
        Printf.eprintf "sha256 selftest FAILED on %S\n" s; exit 1
      end)
    want;
  (* splitmix64 vectors (06-sampler-wire §3), seed 42 *)
  let st = ref 42L in
  List.iter (fun w ->
      let got = Printf.sprintf "%.17g" (Refsample.sm_unit st) in
      if got <> w then begin
        Printf.eprintf "splitmix selftest FAILED: %s <> %s\n"
          got w; exit 1
      end)
    ["0.74156487877182331"; "0.1599103928769201";
     "0.27860113025513866"];
  print_endline "selftest ok"

(* the case vocabulary shared by manifests and '#'-directives
   embedded in a .llp (00-language-spec §7): ONE line syntax, so the
   interpreter can never drift from the manifest driver *)
let case_line c = function
  | ["init"; a; n] ->
    (* one count per atom: a repeated init replaces it in place
       (metispy's dict) *)
    let n = int_of_string n in
    c.c_init <- (if List.mem_assoc a c.c_init
                 then List.map (fun (x, m) -> (x, if x = a then n else m))
                     c.c_init
                 else c.c_init @ [(a, n)]); true
  | "member" :: t :: names when names <> [] -> c.c_members <- c.c_members @ [ (t, names) ]; true
  | ["steps"; n] -> c.c_steps <- int_of_string n; true
  | ["seeds"; n] -> c.c_seeds <- int_of_string n; true
  | ["unknown"; a] -> c.c_unknowns <- c.c_unknowns @ [a]; true
  | ["query"; a] -> c.c_queries <- a :: c.c_queries; true
  | "lik" :: clamps ->
    c.c_liks <- List.map parse_clamp clamps :: c.c_liks; true
  | ["interactive"; s] ->
    (* the additive &: the named stage's CHOICE is resolved by the
       environment, not the sampler ('--run' only; the symbolic
       drivers ignore it) *)
    c.c_interactive <- c.c_interactive @ [s]; true
  | _ -> false

let drive manifest per_case =
  let dir = Filename.dirname manifest in
  let ic = open_in manifest in
  let cur = ref (fresh ()) in
  (try
     while true do
       let l = String.trim (input_line ic) in
       if l = "" || l.[0] = '#' then ()
       else if case_line !cur (split_ws l) then ()
       else match split_ws l with
         | ["case"; n] -> !cur.c_name <- n
         | ["llp"; p] -> !cur.c_llp <- p
         | ["pack"; p] -> !cur.c_pack <- Some p
         | ["registry"; _] -> ()   (* bindings are native: referee-
                                      side only, never symbolic *)
         | ["end"] -> per_case dir !cur; cur := fresh ()
         | _ -> failwith ("bad manifest line: " ^ l)
     done
   with End_of_file -> close_in ic)

(* `#init at(e0, f0) 1` -> `#init at(e0,f0) 1`: whitespace inside an
   atom's innermost parentheses is formatting, never a token boundary
   (metispy directives.squash_atoms) *)
let squash_atoms l =
  let b = Buffer.create (String.length l) in
  let n = String.length l in
  let i = ref 0 in
  while !i < n do
    (if l.[!i] = '(' then
       (* an innermost group: no '(' before its ')' *)
       match String.index_from_opt l (!i + 1) ')' with
       | Some j when not (String.contains (String.sub l (!i + 1)
                                              (j - !i - 1)) '(') ->
         Buffer.add_char b '(';
         String.iter (fun ch ->
             if not (List.mem ch [' '; '\t'; '\n'; '\r'; '\x0b'; '\x0c'])
             then Buffer.add_char b ch)
           (String.sub l (!i + 1) (j - !i - 1));
         Buffer.add_char b ')';
         i := j
       | _ -> Buffer.add_char b '('
     else Buffer.add_char b l.[!i]);
    incr i
  done;
  Buffer.contents b

(* a directive's tokens: python str.split() over the squashed line *)
let split_any_ws s =
  List.filter (fun x -> x <> "")
    (String.split_on_char ' '
       (String.map (fun ch ->
            if List.mem ch ['\t'; '\n'; '\r'; '\x0b'; '\x0c'] then ' '
            else ch) s))

(* --run: a .llp carrying its own case as '#'-directives (lines whose
   first non-blank char is '#'; the lexer drops them, so the compiled
   catalog and its key are identical with or without them). *)
let embedded_case path =
  let ic = open_in path in
  let c = fresh () in
  c.c_name <- Filename.remove_extension (Filename.basename path);
  c.c_llp <- Filename.basename path;
  (try
     while true do
       let l = squash_atoms (String.trim (input_line ic)) in
       if String.length l > 0 && l.[0] = '#' then begin
         let body = String.trim
             (String.sub l 1 (String.length l - 1)) in
         match split_any_ws body with
         | [] -> ()
         | ["plugin"; _] | ["notch"; _] -> ()
           (* the interpreter's: the port plugin and a fitted notch
              overlay bind weights in the REPL (PLUGIN-PORTS.md);
              bindings are referee-side only, never symbolic (as the
              manifest's 'registry') *)
         | (("belief" | "port" | "evaluate" | "expect" | "level") :: _) as parts ->
           (* the instrument's (spec/16 §5): read by --evaluate only *)
           c.c_instrument <- c.c_instrument @ [parts]
         | parts ->
           if not (case_line c parts) then
             failwith ("bad directive: " ^ l)
       end
     done
   with End_of_file -> close_in ic);
  c

(* --diagnostics / --diagnostics-json FILE.llp: compile (includes
   resolved) and list every structured diagnostic (spec 08) — the
   listing is the command's job, so exit 0 whether the compile failed
   or not; the D2 parity gate diffs this against the goldens *)
exception Failed of exn

(* --manifest DOMAIN.YAML: the package's manifest; its levels' generated declarations (spec/16 amendment 1) join
   the program's — the base's when there is one (an extension is diagnosed against the program it extends), else the
   file's *)
let diagnostics_file ?base ?manifest ~json path =
  let load p = Compile.resolve_includes (Parser.parse_file p)
      (Filename.dirname p) in
  (* a pack's BASE must compile: its failure is NOT the pack's
     diagnostics — it propagates (main prints it, exit 1), exactly as
     metispy diagnose() raises *)
  let based = match base with
    | None -> None
    | Some b -> let bast = Iface.with_levels ?manifest (load b) in Some (fst (Compile.compile bast), bast) in
  Diag.reset ();
  (* an include that resolves nowhere lists nothing: it is the command's
     failure (main prints it, exit 1), as metispy's raises *)
  let load p = try (if base = None then Iface.with_levels ?manifest (load p) else load p) with
    | Compile.Lang_error _ as e when Compile.diagnostics () = [] -> raise (Failed e) in
  let would cat = if Catalog.incomplete cat = [] then ignore (Interfaces.check cat) in
  (try
     match based with
     | None ->
       (* a unit that compiles adds what grounding it would refuse
          (type-incomplete, spec 12) *)
       let (cat, _) = Compile.compile (load path) in
       would cat
     | Some (bcat, bast) ->
       (* compile the pack against the base, then admit — admission
          diagnostics join *)
       let (pcat, _) = Compile.compile ~base:(bcat, bast) (load path) in
       would (Catalog.admit bcat pcat)
   with
   | Failed e -> raise e
   | Compile.Lang_error _ | Catalog.Catalog_error _ -> ());
  List.iter (fun d ->
      if json then print_endline (Diag.to_json d)
      else print_string (Diag.render_text d))
    (Compile.diagnostics ())

(* --lint FILE.llp [--manifest domain.yaml] [--strict]: the lint findings
   (spec/08 lint phase) over a program that compiles — metispy's
   `python -m metis.lint`, byte for byte: the findings on stdout, `FILE:
   no lint finding` when none; a program that does not compile lists its
   diagnostics on stderr, exit 2; --strict exits 1 on a finding *)
let lint_file ?manifest ~strict path =
  let ic = open_in_bin path in
  let text = really_input_string ic (in_channel_length ic) in
  close_in ic;
  let ast = Compile.resolve_includes (Parser.parse_file path)
      (Filename.dirname path) in
  match Compile.compile ast with
  | exception (Compile.Lang_error _ | Catalog.Catalog_error _ as e) ->
    (* a LangError carries the compile's diagnostics, a CatalogError the
       kernel typecheck's alone (metispy's e.diagnostics) *)
    let kernel_only = (match e with Catalog.Catalog_error _ -> true | _ -> false) in
    List.iter (fun d ->
        if not kernel_only
           || (match List.assoc_opt d.Diag.code Diag.registry with
               | Some (_, "kernel") -> true | _ -> false)
        then prerr_string (Diag.render_text d))
      (Compile.diagnostics ());
    Printf.eprintf "%s: does not compile; lint reads a compiled program\n" path;
    exit 2
  | (cat, _) ->
    let found = Lint.lint ast cat ~text ?manifest ~path ()
                @ Lint.invariant_init cat (Lint.init_counts text) in
    List.iter (fun d -> print_string (Diag.render_text d)) found;
    if found = [] then Printf.printf "%s: no lint finding\n" path;
    exit (if found <> [] && strict then 1 else 0)

(* metisc FILE.llp: compile only (includes resolved) — a lifted domain
   file passes with its type-abstract advisories (spec 12); a failing
   compile lists each error as `file:line: text`, as the metis shell's
   cannot-serve does, and exits 1 *)
let compile_file path =
  let ast = Compile.resolve_includes (Parser.parse_file path)
      (Filename.dirname path) in
  match compile_warn ast with
  | (cat, _) ->
    Printf.printf "ok %s: %d entries%s\n" cat.Catalog.k_name
      (List.length cat.Catalog.k_entries)
      (if cat.Catalog.k_abstract = [] then ""
       else Printf.sprintf "; abstract %s (grounds through an instance \
                            that completes it)"
           (String.concat " " cat.Catalog.k_abstract))
  | exception (Compile.Lang_error msgs | Catalog.Catalog_error msgs) ->
    let errs = List.filter (fun d -> d.Diag.severity = "error")
        (Compile.diagnostics ()) in
    if errs = [] then
      List.iter (fun m -> prerr_endline ("error: " ^ m)) msgs
    else
      List.iter (fun d ->
          if d.Diag.loc.line > 0 then
            Printf.eprintf "%s:%d: %s\n"
              (if d.Diag.loc.file = "" then "<input>"
               else Filename.basename d.Diag.loc.file) d.Diag.loc.line
              d.Diag.text
          else prerr_endline ("error: " ^ d.Diag.text)) errs;
    exit 1

let run_file path =
  let c = embedded_case path in
  if c.c_steps = 0 then failwith "no #steps directive";
  let seeds = if c.c_seeds = 0 then 1 else c.c_seeds in
  (* the case header first, flushed: a large ground (talespin's 105k
     events take minutes) is not a silent run *)
  Printf.printf "case %s steps=%d seeds=%d\n"
    c.c_name c.c_steps seeds;
  List.iter (fun (a, n) -> Printf.printf "I %s %d\n" a n) c.c_init;
  flush stdout;
  let (_, _, prog) = build (Filename.dirname path) c in
  let events = Refsample.canonical_events prog in
  let queries = List.rev c.c_queries in
  let hits = List.map (fun q -> (q, ref 0)) queries in
  (* '#interactive <stage>': menu on stderr, selection from stdin;
     EOF or junk falls back to the sampler draw, so piped runs
     complete. After EOF every later choice is the sampler's, with no
     menu (stdin stays closed: spec 07 P2). The T/F/Q wire on stdout is
     unchanged. *)
  let eof = ref false in
  let pick stage ws total =
    if !eof || not (List.mem stage c.c_interactive) then None
    else begin
      Printf.eprintf "-- %s: choose an event --\n" stage;
      List.iteri (fun k (i, w) ->
          Printf.eprintf "  %d) %s  (p=%.3f)\n" (k + 1)
            events.(i).Refsample.ev.Ground.ev_name (w /. total)) ws;
      Printf.eprintf "> %!";
      match input_line stdin with
      | exception End_of_file ->
        eof := true;
        prerr_endline "(eof: the sampler from here on)"; None
      | l ->
        (match int_of_string_opt (String.trim l) with
         | Some k when k >= 1 && k <= List.length ws ->
           Some (fst (List.nth ws (k - 1)))
         | _ -> prerr_endline "(unrecognized: sampler)"; None)
    end in
  for seed = 1 to seeds do
    let (trace, final) =
      Refsample.run_trace_pick prog c.c_steps seed ~pick in
    Printf.printf "T %d %s\n" seed
      (match trace with
       | [] -> "-"
       | _ -> String.concat " "
                (List.map (fun i ->
                     events.(i).Refsample.ev.Ground.ev_name) trace));
    print_endline (Refsample.final_line seed final);
    let (_, kappa) = final in
    List.iter (fun (q, r) ->
        if List.exists (fun (a, n) -> a = q && n > 0) kappa then
          incr r)
      hits
  done;
  List.iter (fun (q, r) ->
      Printf.printf "Q %s %d/%d\n" q !r seeds)
    hits

(* --evaluate FILE.llp|CASE.yaml [--brute] [--cost]: the one-tick
   instrument (spec/16 §6, §7) on the file's embedded case — its #init,
   and its #belief / #port / #evaluate / #expect / #level lines — or on a
   case YAML with its manifest. V lines (and N
   belief-read notes, L levels, X failed expectations) on stdout, the
   cost lines on stderr with --cost; exit 1 on a failed #expect, 2 on a
   refusal. --brute is the referee: every world, every path. *)
let evaluate_file path ~brute ~cost =
  match
    (* a case YAML and its manifest (spec/16 §5), or the embedded form;
       then its queries grouped by the world model each runs over *)
    let (base, program, init, dirs) =
      if Filename.check_suffix path ".yaml" then Evaluate.case_of_yaml path
      else
        let c = embedded_case path in
        (Filename.dirname path, c.c_llp, c.c_init, c.c_instrument) in
    (base, init, Evaluate.groups dirs ~program)
  with
  | exception Iface.Yaml_error m -> prerr_endline ("error: " ^ m); exit 1
  | exception Evaluate.Refused (code, m) ->
    Printf.eprintf "refused %s: %s\n" code m; exit 2
  | (base, init, groups) ->
    let mism = ref 0 in
    (* the package's program (not a world model) with its manifest's generated level declarations *)
    let manifest = if Filename.check_suffix path ".yaml" then Some (Evaluate.case_manifest path) else None in
    let program = Option.map (fun m -> Iface.norm (Filename.concat (Filename.dirname m)
                                                     (Iface.str (List.assoc "program" (Iface.read_yaml_block m))))) manifest in
    List.iter (fun (llp, dirs) ->
        let llp = Filename.concat base llp in
        let src = parse_llp (Filename.dirname llp) (Filename.basename llp) in
        (* a disagreement is the instrument's own refusal (level-type, spec/16 §4): the source as it is then *)
        let src = if Some (Iface.norm llp) = program
          then (try Iface.with_levels ?manifest src with Compile.Lang_error _ -> src) else src in
        let (cat, ports) = compile_warn src in
        let prog = Ground.ground cat init in
        match Evaluate.run src cat ports prog ~init:prog.Ground.init dirs ~brute with
        | r ->
          List.iter print_endline r.Evaluate.lines;
          if cost then List.iter prerr_endline r.Evaluate.costs;
          mism := !mism + r.Evaluate.mismatches
        | exception Evaluate.Refused (code, m) ->
          flush stdout; Printf.eprintf "refused %s: %s\n" code m; exit 2)
      groups;
    exit (if !mism > 0 then 1 else 0)

let rec evaluate_args path brute cost = function
  | [] -> evaluate_file path ~brute ~cost
  | "--brute" :: rest -> evaluate_args path true cost rest
  | "--cost" :: rest -> evaluate_args path brute true rest
  | a :: _ -> failwith ("--evaluate: unknown argument " ^ a)

(* --wire PROGRAM.llp [--extension E.llp]...: a domain package's served
   program as the product ground wire (bundle-compiler step 1) — the
   program compiled with its includes, every extension compiled against
   the world so far and admitted over it, the ports merged (metispy
   served_doc), grounded on the program's #init, S its #steps; stdout *)
(* what a rule wire carries of the case's start: nothing about the members the case states, who are the case's *)
let carried_init c =
  let case's = List.concat_map snd c.c_members in
  List.filter (fun (a, _) -> match String.index_opt a '(' with
      | None -> true
      | Some i -> not (List.exists (fun x -> List.mem x case's)
                         (String.split_on_char ',' (String.sub a (i + 1) (String.length a - i - 2))))) c.c_init

let wire_file ?manifest ?(rules = false) ?(rows = false) ?members ?given program extensions =
  let c = embedded_case program in
  let load p = Compile.resolve_includes (Parser.parse_file p)
      (Filename.dirname p) in
  let past = Iface.with_levels ?manifest (load program) in
  let (cat, ports) = compile_warn past in
  let (cat, ports, _) = List.fold_left (fun (cat, ports, (bast : Ast.catalog)) e ->
      let east = load e in
      let (ecat, eports) = compile_warn ~base:(cat, bast) east in
      (Catalog.admit cat ecat, Wire.merge_ports ports eports,
       { bast with Ast.cdecls = bast.Ast.cdecls @ east.Ast.cdecls;
                   cdecl_locs = bast.Ast.cdecl_locs @ east.Ast.cdecl_locs }))
      (cat, ports, past) extensions in
  let cat = match members with
    | Some m -> Catalog.with_members cat m
    | None -> if rules || rows then cat else peopled c cat in
  (* spec 21 §11: the members not given, and what can never fire, dropped *)
  let cat = match given with Some g -> fst (Prune.prune ~given:g cat c.c_init) | None -> cat in
  List.iter print_endline
    (if rows then Rules.rows cat
     else if rules then Rules.lines cat ports (carried_init c) c.c_steps
     else Wire.artifact_lines cat ports (Ground.ground cat c.c_init) c.c_steps)

(* the case's #query atoms in source order, each once (c_queries is built by prepending) *)
let source_queries c =
  List.fold_left (fun acc q -> if List.mem q acc then acc else acc @ [q]) [] (List.rev c.c_queries)

(* spec/17: a member's wire, program key and sidecar, for the link: the program as its manifest has it carried, by its
   events or by its rules (spec 21 §5) *)
let bundle ~manifest ~extensions ~cat ~ports c program =
  let queries = source_queries c in
  let (cat, dropped) = if !Prune.current = [] then (cat, []) else Prune.prune ~given:!Prune.current cat c.c_init in
  (* the sidecar says what the prune dropped (spec 21 §11): a host judges only to what is left *)
  let pruned sc = if dropped = [] then sc else
      let i = String.rindex sc '}' in
      String.sub sc 0 i ^ ", \"pruned\": [" ^ String.concat ", " (List.map (Printf.sprintf "\"%s\"") dropped) ^ "]"
      ^ String.sub sc i (String.length sc - i) in
  let start = Catalog.start cat c.c_init in
  if manifest <> "" && Link.carried_rules (Iface.read_yaml_block manifest) then begin
    let start = Catalog.start cat (carried_init c) in
    let lines = Rules.lines cat ports (carried_init c) c.c_steps in
    let key = Rules.key lines ~stage:(List.hd cat.Catalog.k_stages) start in
    (lines, key, pruned (Sidecar.emit_rules ~program ~extensions ~cat ~key ~init:start ~steps:c.c_steps ~queries))
  end else
    let prog = Ground.ground cat c.c_init in
    (Wire.artifact_lines cat ports prog c.c_steps, Nets.program_key prog,
     pruned (Sidecar.emit ~program ~extensions ~cat ~prog ~init:start ~steps:c.c_steps ~queries))

let member_wire ~manifest program =
  let (cat, ports) = compile_warn (Iface.load_program ~manifest program) in
  bundle ~manifest ~extensions:[] ~cat ~ports (embedded_case program) program

(* a served file and its extensions (the link's one-member image) *)
let package_bundle ~manifest program extensions =
  let c = embedded_case program in
  let load p = Compile.resolve_includes (Parser.parse_file p) (Filename.dirname p) in
  let past = Iface.with_levels ~manifest (load program) in
  let (cat, ports) = compile_warn past in
  let (cat, ports, _) = List.fold_left (fun (cat, ports, (bast : Ast.catalog)) e ->
      let east = load e in
      let (ecat, eports) = compile_warn ~base:(cat, bast) east in
      (Catalog.admit cat ecat, Wire.merge_ports ports eports,
       { bast with Ast.cdecls = bast.Ast.cdecls @ east.Ast.cdecls;
                   cdecl_locs = bast.Ast.cdecl_locs @ east.Ast.cdecl_locs }))
      (cat, ports, past) extensions in
  bundle ~manifest ~extensions ~cat ~ports c program

let rec link_args ?serve ?(exts = []) comp (o : Link.opts) = function
  | [] when Sys.is_directory comp && not (Sys.file_exists (Filename.concat comp "composition.yaml")) ->
    (* a package directory: its one-member image (spec/17 §2) *)
    (match Link.run_package ~bundle:package_bundle o ?serve ~extensions:(List.rev exts) comp with
     | (lines, errors) -> List.iter print_endline lines; exit (if errors > 0 then 1 else 0)
     | exception Iface.Yaml_error m -> prerr_endline ("error: " ^ m); exit 1
     | exception Sys_error m -> prerr_endline ("error: " ^ m); exit 1)
  | [] ->
    (match Link.run ~wire:member_wire o comp with
     | (lines, errors) ->
       List.iter print_endline lines;
       exit (if errors > 0 then 1 else 0)
     | exception Iface.Yaml_error m -> prerr_endline ("error: " ^ m); exit 1
     | exception Sys_error m -> prerr_endline ("error: " ^ m); exit 1)
  | "-o" :: d :: rest -> link_args ?serve ~exts comp { o with out = Some d } rest
  | "--check" :: rest -> link_args ?serve ~exts comp { o with check = true } rest
  | "--tar" :: rest -> link_args ?serve ~exts comp { o with tar = true } rest
  | "--plan" :: f :: rest -> link_args ?serve ~exts comp { o with plans = o.plans @ [f] } rest
  | "--serve" :: f :: rest -> link_args ~serve:f ~exts comp o rest
  | "--extension" :: e :: rest -> link_args ?serve ~exts:(e :: exts) comp o rest
  | a :: _ -> failwith ("--link: unknown argument " ^ a)

(* spec/17 ruling 6: one package's sidecar.json, as the link writes it (the program and its extensions) *)
let sidecar_file ?manifest program extensions =
  let c = embedded_case program in
  let load p = Compile.resolve_includes (Parser.parse_file p) (Filename.dirname p) in
  let past = Iface.with_levels ?manifest (load program) in
  let (cat, _) = compile_warn past in
  let (cat, _) = List.fold_left (fun (cat, (bast : Ast.catalog)) e ->
      let east = load e in
      let (ecat, _) = compile_warn ~base:(cat, bast) east in
      (Catalog.admit cat ecat,
       { bast with Ast.cdecls = bast.Ast.cdecls @ east.Ast.cdecls;
                   cdecl_locs = bast.Ast.cdecl_locs @ east.Ast.cdecl_locs }))
      (cat, past) extensions in
  let cat = peopled c cat in
  let prog = Ground.ground cat c.c_init in
  print_string (Sidecar.emit ~program ~extensions ~cat ~prog ~init:(Catalog.start cat c.c_init) ~steps:c.c_steps ~queries:(source_queries c))

(* --manifest DOMAIN.YAML: the package's manifest, its levels' generated declarations with the program's
   (spec/16 amendment 1) *)
let rec sidecar_args ?manifest program exts = function
  | [] -> sidecar_file ?manifest program (List.rev exts)
  | "--extension" :: e :: rest -> sidecar_args ?manifest program (e :: exts) rest
  | "--manifest" :: m :: rest -> sidecar_args ~manifest:m program exts rest
  | a :: _ -> failwith ("--sidecar: unknown argument " ^ a)

(* --members TYPE=a,b: an open type's members, for a wire that must hold them all (spec 21) *)
let members_arg s = match String.index_opt s '=' with
  | Some i -> (String.sub s 0 i, List.filter (( <> ) "")
                 (String.split_on_char ',' (String.sub s (i + 1) (String.length s - i - 1))))
  | None -> failwith ("--members: want TYPE=a,b, got " ^ s)

let rec wire_args ?manifest ?rules ?rows ?members ?given program exts = function
  | [] -> wire_file ?manifest ?rules ?rows ?members ?given program (List.rev exts)
  | "--extension" :: e :: rest -> wire_args ?manifest ?rules ?rows ?members ?given program (e :: exts) rest
  | "--manifest" :: m :: rest -> wire_args ~manifest:m ?rules ?rows ?members ?given program exts rest
  | "--members" :: m :: rest ->
    wire_args ?manifest ?rules ?rows ~members:(Option.value ~default:[] members @ [ members_arg m ]) ?given
      program exts rest
  (* --given TYPE=a,b: of TYPE's members only these come from outside (spec 21 §11) *)
  | "--given" :: m :: rest ->
    wire_args ?manifest ?rules ?rows ?members ~given:(Option.value ~default:[] given @ [ members_arg m ])
      program exts rest
  | a :: _ -> failwith ("--wire: unknown argument " ^ a)

let () =
  (try match Array.to_list Sys.argv with
  | _ :: "--wire" :: program :: rest -> wire_args program [] rest
  (* spec 21: the rules as written, for the matching runtime *)
  | _ :: "--rules" :: program :: rest -> wire_args ~rules:true program [] rest
  (* spec 21 §4: what it says under its interfaces, for a host that reads it *)
  | _ :: "--rows" :: program :: rest -> wire_args ~rows:true program [] rest
  | [_; "--levels"; manifest] ->
    (* spec/16 amendment 1: the declarations the manifest's levels: block generates for its program, one per line
       (the parity golden: metispy's catalog.level_decls prints the same) *)
    let man = Iface.read_yaml_block manifest in
    let program = Filename.concat (Filename.dirname manifest) (Iface.str (List.assoc "program" man)) in
    let ast = Compile.resolve_includes (Parser.parse_file program) (Filename.dirname program) in
    List.iter (fun d -> print_endline (Ast.decl_line d)) (Iface.level_decls manifest ast)
  | _ :: "--sidecar" :: program :: rest -> sidecar_args program [] rest
  | _ :: "--link" :: comp :: rest ->
    link_args comp { Link.out = None; check = false; tar = false; build = false; plans = [] } rest
  | _ :: "build" :: rest ->
    (* spec/17 §7: metisc build [DIR] [-o OUT] [--tar]: the stale members compiled, the rest reused, linked *)
    let (dir, rest) = match rest with d :: r when d <> "" && d.[0] <> '-' -> (d, r) | r -> (".", r) in
    link_args (Filename.concat dir "composition.yaml")
      { Link.out = None; check = false; tar = false; build = true; plans = [] } rest
  | _ :: "check" :: rest ->
    (* spec/17 §7: metisc check [DIR] = --interface, then --link --check *)
    let dir = match rest with d :: _ -> d | [] -> "." in
    let comp = Filename.concat dir "composition.yaml" in
    (match Link.interface comp with
     | (lines, errors) ->
       List.iter print_endline lines;
       if errors > 0 then exit 1;
       link_args comp { Link.out = None; check = true; tar = false; build = false; plans = [] } []
     | exception Iface.Yaml_error m -> prerr_endline ("error: " ^ m); exit 1
     | exception Sys_error m -> prerr_endline ("error: " ^ m); exit 1)
  | _ :: "--evaluate" :: llp :: rest -> evaluate_args llp false false rest
  | [_; "--selftest"] -> selftest ()
  | [_; "--keys"; manifest] -> drive manifest key_case
  | [_; "--roundtrip"; manifest] -> drive manifest roundtrip_case
  | [_; "--sample"; manifest] -> drive manifest sample_case
  | [_; "--run"; llp] -> run_file llp
  | [_; "--interface"; comp] ->
    (* spec/15 §6: the listing on stdout; exit 0 clean, 1 on errors *)
    (match Link.interface comp with
     | (lines, errors) ->
       List.iter print_endline lines;
       exit (if errors > 0 then 1 else 0)
     | exception Iface.Yaml_error m ->
       prerr_endline ("error: " ^ m); exit 1
     | exception Sys_error m ->
       prerr_endline ("error: " ^ m); exit 1)
  | [_; "--diag-registry"] ->
    (* code severity migrated|pending — diffed by metispy so the two
       registries cannot drift *)
    List.iter (fun (c, (sev, phase)) ->
        Printf.printf "%s %s %s\n" c sev phase) Diag.registry
  | _ :: "--lint" :: llp :: rest ->
    let rec go ?manifest strict = function
      | [] -> lint_file ?manifest ~strict llp
      | "--manifest" :: m :: r -> go ~manifest:m strict r
      | "--strict" :: r -> go ?manifest true r
      | a :: _ -> failwith ("--lint: unknown argument " ^ a) in
    go false rest
  | _ :: ("--diagnostics" | "--diagnostics-json" as f) :: llp :: rest ->
    let rec go ?base ?manifest = function
      | [] -> diagnostics_file ?base ?manifest ~json:(f = "--diagnostics-json") llp
      | "--base" :: b :: r -> go ~base:b ?manifest r
      | "--manifest" :: m :: r -> go ?base ~manifest:m r
      | a :: _ -> failwith (f ^ ": unknown argument " ^ a) in
    go rest
  | [_; llp] when Filename.check_suffix llp ".llp" -> compile_file llp
  | [_; manifest] -> drive manifest run_case
  | _ ->
    prerr_endline
      "usage: metisc <manifest> | <file.llp> (compile only) | \
       --keys <manifest> | \
       --roundtrip <manifest> | --sample <manifest> | \
       --run <file.llp> | --evaluate <file.llp|case.yaml> [--brute] [--cost] | --wire <program.llp> [--extension \
       <e.llp>]... | --diagnostics[-json] <file.llp> [--base \
       <base.llp>] | --lint <file.llp> [--manifest <domain.yaml>] [--strict] | --diag-registry | --selftest\n\
       (--diagnostics* LIST diagnostics and exit 0 even when errors are \
       listed — a listing, not a compile; use --run or a manifest for \
       pass/fail)";
    exit 2
   with
   | Compile.Lang_error msgs | Catalog.Catalog_error msgs ->
     List.iter (fun m -> prerr_endline ("error: " ^ m)) msgs; exit 1
   | Parser.Parse_error m ->
     prerr_endline ("parse error: " ^ m); exit 1
   | Lexer.Lex_error m ->
     prerr_endline ("lex error: " ^ m); exit 1
   | Failure m -> prerr_endline ("error: " ^ m); exit 1)
