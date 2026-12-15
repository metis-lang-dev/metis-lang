/* SPDX-License-Identifier: Apache-2.0 */
/* A rule wire through the C ABI (spec 21): corpus/types/home.llp, its members arriving at run time. */
#include <stdio.h>
#include <string.h>

#include "metis_rt.h"

static int fails = 0;
#define CHECK(x) do { if (!(x)) { ++fails; printf("FAIL %d: %s (%s)\n", __LINE__, #x, metis_rt_error(rt)); } } while (0)

static metis_rt_status say(metis_rt* rt, const char* line) { return metis_rt_do(rt, &line, 1, NULL); }

int main(int argc, char** argv) {
    metis_rt* rt = metis_rt_new();
    metis_rt_event ev;
    metis_rt_step_result r;
    char a[65], b[65], snap[4096];
    size_t n = 0, len = 0;
    int matched = 0;
    const char* dim = "dim";
    const char* nope = "nope";
    if (argc < 2) return 2;
    CHECK(metis_rt_load(rt, argv[1], NULL, 0, NULL, 0) == METIS_RT_OK);
    CHECK(metis_rt_matched(rt, &matched) == METIS_RT_OK && matched == 1);
    CHECK(metis_rt_n_events(rt, &n) == METIS_RT_OK && n == 0);
    CHECK(metis_rt_program_key(rt, NULL, NULL, 0, a) == METIS_RT_OK);

    /* nobody declared the hall or the lamp */
    CHECK(say(rt, "+in_room(lamp, hall)") == METIS_RT_EARG);
    CHECK(say(rt, "+in_room(lamp,hall)") == METIS_RT_EARG && strstr(metis_rt_error(rt), "is no device"));
    CHECK(metis_rt_member(rt, "room", "hall") == METIS_RT_OK);
    CHECK(metis_rt_member(rt, "dimmer", "lamp") == METIS_RT_OK);
    CHECK(metis_rt_member(rt, "dimmer", "lamp") == METIS_RT_OK);   /* again, alike */
    CHECK(metis_rt_member(rt, "heater", "lamp") == METIS_RT_EARG); /* it is a dimmer */
    CHECK(metis_rt_member(rt, "quality", "smell") == METIS_RT_EARG); /* closed */
    CHECK(metis_rt_member(rt, "heater", "boiler") == METIS_RT_EARG); /* the program's own */
    CHECK(metis_rt_program_key(rt, NULL, NULL, 0, b) == METIS_RT_OK && strcmp(a, b) != 0);

    /* a light does what lights do: the dark hall is mended by beginning, then a dimmer is dimmed */
    CHECK(say(rt, "+in_room(lamp,hall)") == METIS_RT_OK);
    CHECK(metis_rt_snapshot(rt, snap, sizeof snap, &len) == METIS_RT_OK && strstr(snap, "count idle(lamp) 1"));
    CHECK(metis_rt_member(rt, "heater", "stove") == METIS_RT_OK);    /* it brings its idle, and takes it away */
    CHECK(metis_rt_member_leave(rt, "stove") == METIS_RT_OK);
    CHECK(metis_rt_snapshot(rt, snap, sizeof snap, &len) == METIS_RT_OK && !strstr(snap, "stove"));
    CHECK(say(rt, "+is(hall,light_level,low)") == METIS_RT_OK);
    CHECK(metis_rt_snapshot(rt, snap, sizeof snap, &len) == METIS_RT_OK && strstr(snap, "member dimmer lamp"));
    CHECK(metis_rt_step(rt, &r, &ev) == METIS_RT_OK && r == METIS_RT_FIRED);
    CHECK(strcmp(ev.name, "mend[R=hall,Q=light_level,L=low,X=lamp,D=begin]") == 0);
    CHECK(metis_rt_mask_rules(rt, &nope, 1) == METIS_RT_EARG);
    CHECK(metis_rt_mask_rules(rt, &dim, 1) == METIS_RT_OK);
    CHECK(metis_rt_step(rt, &r, &ev) == METIS_RT_OK && strcmp(ev.name, "to_rest") == 0);

    /* the rules themselves, and what one can ever do: no event is met by asking */
    {
        metis_rt_rule_def d;
        const char* vars[] = {"X", "Q"};
        const char* vals[] = {"lamp", "light_level"};
        const char* bad[] = {"Z"};
        const char* const* names = NULL;
        size_t before = 0, after = 0;
        CHECK(metis_rt_n_rules(rt, &n) == METIS_RT_OK && n == 5);
        CHECK(metis_rt_rule_at(rt, 0, &d) == METIS_RT_OK && strcmp(d.name, "mend") == 0 && d.n_vars == 5);
        CHECK(strcmp(d.vars[3], "X") == 0 && strcmp(d.types[3], "device") == 0);
        CHECK(d.n_persist == 1 && strcmp(d.persist[0], "in_room(X,R)") == 0);
        CHECK(d.n_guards == 1 && strcmp(d.guards[0], "mends(X,D,Q,L)") == 0);
        CHECK(metis_rt_rule_at(rt, 5, &d) == METIS_RT_EARG);
        CHECK(metis_rt_n_events(rt, &before) == METIS_RT_OK);
        CHECK(metis_rt_instances(rt, "mend", vars, vals, 2, 0, &names, &n) == METIS_RT_OK && n == 2);
        CHECK(strcmp(names[0], "mend[R=hall,Q=light_level,L=high,X=lamp,D=end]") == 0);
        CHECK(metis_rt_instances(rt, "mend", vars, vals, 2, 1, &names, &n) == METIS_RT_OK && n == 1);
        CHECK(metis_rt_instances(rt, "mend", bad, vals, 1, 1, &names, &n) == METIS_RT_EARG);
        CHECK(metis_rt_instances(rt, "nope", NULL, NULL, 0, 1, &names, &n) == METIS_RT_EARG);
        CHECK(metis_rt_n_events(rt, &after) == METIS_RT_OK && after == before);
    }

    /* back to the snapshot, unmasked: the members are back with it */
    CHECK(metis_rt_mask_rules(rt, NULL, 0) == METIS_RT_OK);
    CHECK(metis_rt_restore(rt, snap) == METIS_RT_OK);
    CHECK(metis_rt_step(rt, &r, &ev) == METIS_RT_OK && metis_rt_step(rt, &r, &ev) == METIS_RT_OK);
    CHECK(strcmp(ev.name, "dim[X=lamp]") == 0);
    CHECK(metis_rt_member_leave(rt, "lamp") == METIS_RT_EARG);     /* still held */
    CHECK(say(rt, "-dimmed(lamp)") == METIS_RT_OK && say(rt, "-in_room(lamp,hall)") == METIS_RT_OK);
    CHECK(metis_rt_member_leave(rt, "lamp") == METIS_RT_OK);
    CHECK(say(rt, "+idle(lamp)") == METIS_RT_EARG);

    printf("rule wire: %s (%d failures)\n", fails ? "FAILING" : "OK", fails);
    metis_rt_free(rt);
    return fails ? 1 : 0;
}
