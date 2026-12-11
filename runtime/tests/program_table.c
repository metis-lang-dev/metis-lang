/* SPDX-License-Identifier: Apache-2.0 */
/* ABI 4, in C: the loaded program read back through the handle (its event
 * table, atoms, stages, init and ports) and metispy's program_key computed
 * by the runtime. The expected keys are an independent implementation's
 * (metis-runtime's Go reading of the same wire, the canonical body built
 * and hashed whole); live_weights' 1/3 weight checks %.17g.
 *
 * usage: metis_rt_program_table <fixtures>/live_weights.wire */
#include <stdio.h>
#include <string.h>

#include "metis_rt.h"

static int fails = 0;
#define CHECK(c, what)                                     \
    do {                                                   \
        if (!(c)) {                                        \
            fprintf(stderr, "FAIL %s (%s)\n", what, #c);   \
            ++fails;                                       \
        }                                                  \
    } while (0)

int main(int argc, char** argv) {
    static const char* stages[] = {"s0"};
    metis_rt* rt;
    size_t n = 0, i;
    metis_rt_event_def d;
    const char* name = NULL;
    const char* const* names = NULL;
    const metis_rt_atom_count* init = NULL;
    uint32_t id = 0;
    int found = 0, init_stage = -1;
    char key[65];
    metis_rt_count at[1];
    if (argc != 2) {
        fprintf(stderr, "usage: metis_rt_program_table <live_weights.wire>\n");
        return 2;
    }
    rt = metis_rt_new();
    CHECK(metis_rt_event_at(rt, 0, &d) == METIS_RT_ENOPROGRAM, "no program yet");
    if (metis_rt_load(rt, argv[1], NULL, 0, stages, 1) != METIS_RT_OK) {
        fprintf(stderr, "load: %s\n", metis_rt_error(rt));
        return 1;
    }
    CHECK(metis_rt_n_events(rt, &n) == METIS_RT_OK && n == 3, "three events");
    for (i = 0; i < n; ++i) {
        CHECK(metis_rt_event_at(rt, i, &d) == METIS_RT_OK, "event_at");
        CHECK(d.kind == METIS_RT_CLAUSE && d.post == -1 && d.stage == 0 && d.canon == (int)i, "a clause in place");
        CHECK(d.n_consume == 1 && d.n_produce == 1 && d.n_persist == 0, "takes one, leaves one");
        CHECK(metis_rt_atom_name(rt, d.consume[0].atom, &name) == METIS_RT_OK && strcmp(name, "tok") == 0, "takes tok");
    }
    CHECK(metis_rt_event_at(rt, 0, &d) == METIS_RT_OK && strcmp(d.name, "to_x") == 0 &&
              d.weight > 0.33 && d.weight < 0.34, "to_x, 1/3");
    CHECK(metis_rt_event_at(rt, n, &d) == METIS_RT_EARG, "no event past the end");
    CHECK(metis_rt_atom_id(rt, "tok", &id, &found) == METIS_RT_OK && found, "tok's id");
    CHECK(metis_rt_atom_name(rt, id, &name) == METIS_RT_OK && strcmp(name, "tok") == 0, "and back");
    CHECK(metis_rt_atom_id(rt, "nowhere", &id, &found) == METIS_RT_OK && !found, "no such atom");
    CHECK(metis_rt_stages(rt, &names, &n, &init_stage) == METIS_RT_OK && n == 1 &&
              strcmp(names[0], "s0") == 0 && init_stage == 0, "one stage, s0");
    CHECK(metis_rt_init(rt, &init, &n) == METIS_RT_OK && n == 1 && init[0].n == 1, "init tok 1");
    CHECK(metis_rt_ports(rt, "weight", &names, &n) == METIS_RT_OK && n == 0, "no weight ports");
    CHECK(metis_rt_ports(rt, "other", &names, &n) == METIS_RT_EARG, "no such port kind");
    CHECK(metis_rt_program_key(rt, NULL, NULL, 0, key) == METIS_RT_OK &&
              strcmp(key, "7e558c0a6817347afa29f3698c5b45ffc545ec692272ad6d655d241820aef57c") == 0,
          "the bundle key");
    at[0].atom = "x";
    at[0].n = 2;
    CHECK(metis_rt_program_key(rt, "s0", at, 1, key) == METIS_RT_OK &&
              strcmp(key, "dab93fd4b3ff44af15449603f46476fa1afd48bddb7fce6bf08b9dd681a240a5") == 0,
          "the key at s0 with x:2");
    metis_rt_free(rt);
    printf("program table: %s\n", fails ? "FAILED" : "ok");
    return fails != 0;
}
